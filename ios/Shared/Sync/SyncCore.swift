import CryptoKit
import Foundation
import Security

// Sync between the devices of one person in the local network. Protocol: docs/SYNC.md.

enum SyncError: LocalizedError, Equatable {
    case notPaired
    case unreachable
    case permission            // the Local Network switch of this app is off
    case rejected(String)
    case server(String)
    case message(String)       // in words, from the other device
    case protocolError
    case closed

    var errorDescription: String? {
        switch self {
        case .notPaired: return "还没有添加其他设备"
        case .unreachable: return "找不到。请确认它开着，并与这台设备在同一个网络里。"
        case .permission: return "没有「本地网络」权限。请在系统设置里为月影输入法打开它。"
        case .rejected("unpaired"): return "它还不认识这台设备，组里有别的设备在线时会自动介绍"
        case .rejected("removed"): return "这台设备已被移出设备组，要扫码重新加入"
        case .rejected("no-pairing"): return "二维码已失效，请重新生成"
        case .rejected("busy"): return "它暂时拒绝连接，请稍后再试"
        case .rejected(let code): return "它拒绝了连接（\(code)）"
        case .server("disabled"): return "它关闭了这项同步"
        case .server(let code): return "同步失败（\(code)）"
        case .message(let text): return text
        case .protocolError: return "数据校验失败，请重新配对"
        case .closed: return "连接已断开"
        }
    }
}

// MARK: - crypto

enum SyncCrypto {
    static let pairSalt = Data("AY-IME pair v1".utf8)
    static let sessionInfo = Data("AY-IME session v1".utf8)
    static let memberSalt = Data("AY-IME member v1".utf8)

    static func random(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "no secure random bytes")
        return data
    }

    /// Long-term key shared with one computer, derived from the one-time pairing secret.
    static func deviceKey(secret: Data, computerID: String, deviceID: String) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: pairSalt,
                                         info: Data("\(computerID)|\(deviceID)".utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    /// Key shared by two devices of the group that know each other's public key.
    static func memberKey(_ mine: P256.KeyAgreement.PrivateKey, me: String, peer: Member) -> Data? {
        guard let point = Data(base64Encoded: peer.key), let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: point),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: theirs) else { return nil }
        let digest = secret.withUnsafeBytes { SHA256.hash(data: $0) }
        let ids = [me, peer.id].sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }.joined(separator: "|")
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(digest)), salt: memberSalt,
                                         info: Data(ids.utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    /// A device of the group vouches for another one to a third, with the key that the two of them share.
    static func introduction(of member: Member, joined: Double, key: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: member.introduced(joined), using: SymmetricKey(data: key)))
    }

    static func isIntroduction(_ mac: Data, of member: Member, joined: Double, key: Data) -> Bool {
        joined > 0 && joined < 1e15
            && HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: member.introduced(joined), using: SymmetricKey(data: key))
    }

    /// The same text has the same id on every device.
    static func clipID(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Per-connection keys: client→server and server→client.
    static func sessionKeys(deviceKey: Data, clientNonce: Data, serverNonce: Data) -> (send: SymmetricKey, receive: SymmetricKey) {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: deviceKey), salt: clientNonce + serverNonce,
                                         info: sessionInfo, outputByteCount: 64)
        let bytes = key.withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: bytes.prefix(32)), SymmetricKey(data: bytes.suffix(32)))
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    static func seal(_ plain: Data, key: SymmetricKey, counter: UInt64) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: nonce(counter))
        return box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: SymmetricKey, counter: UInt64) throws -> Data {
        guard sealed.count >= 16 else { throw SyncError.protocolError }
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce(counter), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw SyncError.protocolError
        }
    }

    static func base64URLDecode(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }
}

// MARK: - messages

/// What a device gives a new one, so that the rest of the group lets it in: for every member a proof
/// that only the two could have made.
struct Introductions: Codable, Sendable {
    var joined: Double          // when the new one joined; the proofs are about that
    var macs: [String: Data]    // by the id of the member
}

/// One of them, shown to that member. docs/SYNC.md
struct Ticket: Codable, Equatable, Sendable {
    var by: String
    var joined: Double
    var mac: Data
}

struct SyncRequest: Codable, Sendable {
    var op: String
    var name: String?
    var after: Double?
    var text: String?
    var installation: String?
    var files: [DictFile]?
    var services: [AiService]?
    var prefs: AiPrefs?
    var cloud: CloudAccount?        // for versions that know only one storage
    var clouds: [CloudAccount]?
    var settings: SharedSettings?
    var service: String?
    var target: String?
    var member: Member?             // pair: the device that asks
    var members: [Member]?
    var strange: Bool?              // ping: there are members who may not know this device yet
    var have: [String: Double]?     // clip.sync: id → time
    var seen: [String: Double]?
    var items: [ClipItem]?
    var wait: Double?
    var mv: Double?                 // the members and AI settings of the other side as last heard
    var av: Double?
}

struct SyncResponse: Codable, Sendable {
    var ok: Bool?
    var error: String?
    var message: String?
    var text: String?
    var ai: Bool?
    var services: [AiService]?
    var prefs: AiPrefs?
    var cloud: CloudAccount?
    var clouds: [CloudAccount]?
    var settings: SharedSettings?
    var sharesSettings: Bool?       // ping
    var intro: Introductions?
    var account: Bool?
    var name: String?
    var addresses: [String]?
    var port: UInt16?
    var serviceName: String?
    var clipboard: Bool?
    var dictionary: Bool?
    var seq: Double?
    var items: [ClipItem]?
    var installation: String?
    var files: [DictFile]?
    var members: [Member]?          // missing: a version that only knew computers and their phones
    var want: [String]?
    var mv: Double?
    var av: Double?

    static func error(_ code: String) -> SyncResponse { SyncResponse(ok: false, error: code) }
}

/// A copied text as it is sent. `time`: ms, or seconds in protocol 1.
struct ClipItem: Codable, Hashable, Sendable {
    var seq: Double?
    var text: String
    var time: Double
    var from: String
}

/// A Rime user-dictionary snapshot (`*.userdb.txt`); `data` is base64 in JSON.
struct DictFile: Codable, Sendable {
    var name: String
    var data: Data

    /// Personal words in the snapshot ("code \tword\tc=<commits> d=… t=…"); removed ones have c <= 0.
    var wordCount: Int {
        let mark = Data("\tc=".utf8)
        return data.split(separator: UInt8(ascii: "\n")).reduce(0) { count, line in
            guard line.first != UInt8(ascii: "#"), let r = line.range(of: mark), r.upperBound < line.endIndex,
                  (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(line[r.upperBound]) else { return count }
            return count + 1
        }
    }

    static func isValidName(_ name: String) -> Bool {
        name.hasSuffix(".userdb.txt") && !name.hasPrefix(".") && name.count <= 128
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}

// MARK: - pairing link

/// `ayime://pair?v=1&id=…&n=…&sn=…&a=…&p=…&s=…` from the QR code on another device.
struct PairingLink: Equatable, Sendable {
    let peerID: String
    let kind: String
    let name: String
    let serviceName: String
    let addresses: [String]
    let port: UInt16
    let secret: Data

    static let maxAddresses = 8

    init?(url: URL) {
        guard url.scheme?.lowercased() == "ayime", url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var q: [String: String] = [:]
        for item in items { q[item.name] = item.value ?? "" }
        guard q["v"] == "1", let id = q["id"], Member.isValidID(id),
              let portText = q["p"], let port = UInt16(portText), port > 0,
              let secretText = q["s"], let secret = SyncCrypto.base64URLDecode(secretText), secret.count == 32
        else { return nil }
        peerID = id
        kind = ["phone", "pad"].contains(q["k"]) ? q["k"]! : "pc"
        let rawName = (q["n"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = rawName.isEmpty ? (kind == "pc" ? "电脑" : "手机") : String(rawName.prefix(40))
        serviceName = Member.cut(q["sn"] ?? "", bytes: 63)
        addresses = (q["a"] ?? "").split(separator: ",").map(String.init).filter(LocalNetwork.isIPv4).prefix(Self.maxAddresses).map { $0 }
        self.port = port
        self.secret = secret
    }

    /// What this device shows for another one to scan.
    static func url(id: String, name: String, kind: String, addresses: [String], port: UInt16, secret: Data) -> URL? {
        var parts = URLComponents()
        parts.scheme = "ayime"
        parts.host = "pair"
        let s = secret.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        parts.queryItems = [("v", "1"), ("id", id), ("k", kind), ("n", name), ("sn", id), ("a", addresses.joined(separator: ",")),
                            ("p", String(port)), ("s", s)].map { URLQueryItem(name: $0.0, value: $0.1) }
        return parts.url
    }
}

// MARK: - stored state

/// The one computer that earlier versions were paired with.
struct PairedComputer: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var serviceName: String
    var addresses: [String]
    var port: UInt16
    var pairedAt: Double
}

/// Sync bookkeeping shared by the app and the keyboard (`sync.json` in the App Group).
struct SyncState: Codable, Equatable, Sendable {
    var deviceID = ""
    var group = DeviceGroup(me: Member(id: ""))
    var lastDictError: String?
    var ownWords: Int?                 // personal words at the last merge
    var dictSyncRequested = false      // the app asked the keyboard to sync on its next appearance
    /// Introductions to members that have not met this device yet, by their id.
    var tickets: [String: Ticket] = [:]
    /// Left the group: a common cloud storage does not bring this device back.
    var staysOut = false
    /// Only used when the keychain is not available (e.g. a build without the keychain entitlement).
    var fallbackKeys: [String: Data] = [:]

    var deviceName: String { group.me.given.isEmpty ? DeviceModel.name : group.me.given }
    var lastDictSync: Double { group.peers.map(\.lastDict).max() ?? 0 }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case deviceID, group, lastDictError, ownWords, dictSyncRequested, tickets, staysOut, fallbackKeys
        case computer, fallbackKey, customName      // earlier versions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = (try? c.decode(String.self, forKey: .deviceID)) ?? ""
        group = (try? c.decode(DeviceGroup.self, forKey: .group)) ?? DeviceGroup(me: Member(id: deviceID))
        if let name = try? c.decode(String.self, forKey: .customName), group.me.named == 0 {   // build 10
            (group.me.given, group.me.named) = (name, max(1, group.me.updated))
        }
        lastDictError = try? c.decode(String.self, forKey: .lastDictError)
        ownWords = try? c.decode(Int.self, forKey: .ownWords)
        dictSyncRequested = (try? c.decode(Bool.self, forKey: .dictSyncRequested)) ?? false
        tickets = (try? c.decode([String: Ticket].self, forKey: .tickets)) ?? [:]
        staysOut = (try? c.decode(Bool.self, forKey: .staysOut)) ?? false
        fallbackKeys = (try? c.decode([String: Data].self, forKey: .fallbackKeys)) ?? [:]
        guard !c.contains(.group), let computer = try? c.decode(PairedComputer.self, forKey: .computer) else { return }
        var member = Member(id: computer.id)
        (member.name, member.kind, member.sn) = (computer.name, "pc", computer.serviceName)
        (member.a, member.p, member.joined) = (computer.addresses, computer.port, 1)
        group.all = [Peer(member: member)]
        group.me.joined = 1
        if let key = try? c.decode(Data.self, forKey: .fallbackKey) { fallbackKeys[computer.id] = key }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(deviceID, forKey: .deviceID)
        try c.encode(group, forKey: .group)
        try c.encodeIfPresent(lastDictError, forKey: .lastDictError)
        try c.encodeIfPresent(ownWords, forKey: .ownWords)
        try c.encode(dictSyncRequested, forKey: .dictSyncRequested)
        try c.encode(tickets, forKey: .tickets)
        try c.encode(staysOut, forKey: .staysOut)
        try c.encode(fallbackKeys, forKey: .fallbackKeys)
    }

    /// Keeps what a member gave this device for those who have never heard of it.
    mutating func keep(_ intro: Introductions?, from id: String) {
        guard let intro else { return }
        for (to, mac) in intro.macs where mac.count == 32 && group[to]?.lastSeen == 0 { tickets[to] = Ticket(by: id, joined: intro.joined, mac: mac) }
    }

    /// A new device for everybody else.
    fileprivate mutating func renew() {
        deviceID = UUID().uuidString.lowercased()
        let old = group.me
        group = DeviceGroup(me: Member(id: deviceID))
        group.me.mergeName(old)
        lastDictError = nil
        ownWords = nil
        dictSyncRequested = false
        tickets = [:]
        fallbackKeys = [:]
    }

    /// What the others are told about this device. No address: the network knows where it is.
    fileprivate mutating func describe() {
        let (name, kind) = (deviceName, DeviceModel.kind)
        guard group.me.name != name || group.me.kind != kind || group.me.sn != deviceID else { return }
        (group.me.name, group.me.kind, group.me.sn) = (name, kind, deviceID)
        group.me.updated = max((Date().timeIntervalSince1970 * 1000).rounded(), group.me.updated + 1)
    }
}

enum SyncStore {
    static let maxClipboardBytes = 1024 * 1024
    private static let identityAccount = "identity"
    /// Several connections read and write at the same time.
    private static let lock = NSRecursiveLock()

    // The app and the keyboard are separate processes; every write replaces the
    // file atomically and is preceded by a fresh read.
    static var url: URL { AppGroup.root.appendingPathComponent("sync.json") }

    private static func read() -> (state: SyncState, isNew: Bool) {
        var state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? SyncState()
        guard Member.isValidID(state.deviceID) else {
            state.renew()
            return (state, true)
        }
        return (state, false)
    }

    static func load() -> SyncState {
        lock.lock()
        defer { lock.unlock() }
        let (state, isNew) = read()
        if isNew { write(state) }
        return state
    }

    /// Reads, changes and writes back; the other process is told when the devices changed.
    @discardableResult
    static func update(_ change: (inout SyncState) -> Void) -> SyncState {
        lock.lock()
        defer { lock.unlock() }
        let (before, isNew) = read()
        var state = before
        change(&state)
        guard isNew || state != before else { return state }
        write(state)
        if state.group.members != before.group.members { CrossProcessNotification.devicesChanged.post() }
        return state
    }

    private static func write(_ state: SyncState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: keys

    /// The key pair of this device, made when it is first needed. nil: the keychain is locked.
    static func identity() -> P256.KeyAgreement.PrivateKey? {
        lock.lock()
        defer { lock.unlock() }
        let state = load()
        var stored: Data?
        switch SyncKeychain.load(account: identityAccount) {
        case .success(let data): stored = data
        case .failure(let status) where status.code == errSecInteractionNotAllowed: return nil
        case .failure: stored = state.fallbackKeys[identityAccount]
        }
        if let stored, let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: stored) {
            introduce(key)
            return key
        }
        // A backup restored on another device brings the file but not the key: that is another device.
        if !state.group.me.key.isEmpty { update { $0.renew() } }
        let key = P256.KeyAgreement.PrivateKey()
        if !SyncKeychain.add(key.rawRepresentation, account: identityAccount) {
            if case .success(let data) = SyncKeychain.load(account: identityAccount),   // the other process was faster
               let theirs = try? P256.KeyAgreement.PrivateKey(rawRepresentation: data) {
                introduce(theirs)
                return theirs
            }
            update { $0.fallbackKeys[identityAccount] = key.rawRepresentation }
        }
        introduce(key)
        return key
    }

    private static func introduce(_ key: P256.KeyAgreement.PrivateKey) {
        let point = key.publicKey.x963Representation.base64EncodedString()
        update {
            $0.group.me.key = point
            $0.describe()
        }
    }

    /// Any device of the group, this one too. An empty name: its own one again.
    static func rename(_ id: String, _ name: String) {
        let name = Member.cut(name.trimmingCharacters(in: .whitespacesAndNewlines), bytes: 120)
        update {
            $0.group.rename(id, name, now: (Date().timeIntervalSince1970 * 1000).rounded())
            $0.describe()
        }
    }

    static func savePairKey(_ key: Data, for id: String) {
        SyncKeychain.delete(account: id)
        if !SyncKeychain.add(key, account: id) { update { $0.fallbackKeys[id] = key } }
    }

    static func pairKey(for id: String) -> Data? {
        if case .success(let key) = SyncKeychain.load(account: id) { return key }
        return load().fallbackKeys[id]
    }

    /// This device leaves the group: new id, new key.
    static func leaveGroup() {
        lock.lock()
        defer { lock.unlock() }
        for peer in load().group.all { SyncKeychain.delete(account: peer.id) }
        SyncKeychain.delete(account: identityAccount)
        update {
            $0.renew()
            $0.staysOut = true
        }
    }

    // MARK: the group and the cloud

    /// Who has the sync password belongs to the same person: devices with a common storage are one
    /// group, without a QR code. nil: this one left, and stays out until somebody asks it in.
    static func cloudMembers() -> [Member]? {
        let state = load()
        guard !state.staysOut else { return nil }
        guard state.group.me.joined == 0, state.group.me.removed == 0 else { return state.group.members }
        return update { $0.group.me.joined = (Date().timeIntervalSince1970 * 1000).rounded(.down) }.group.members
    }

    static func hearFromCloud(_ members: [Member]) {
        update { if !$0.staysOut { $0.group.hear(members, from: "") } }
    }
}

/// Device keys live in the keychain, shared with the keyboard through the shared
/// keychain access group (or the App Group access group).
enum SyncKeychain {
    private static let service = "com.atlanyuey.ayime.sync"

    private static func base(_ account: String, accessGroup: String?) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    struct Failure: Error { var code: OSStatus }

    /// Fails if there is one already.
    static func add(_ key: Data, account: String) -> Bool {
        // Default group first (uses the first entry of keychain-access-groups, shared
        // by both the app and the keyboard); fall back to the App Group ID if needed.
        for group in [nil, AppGroup.identifier] as [String?] {
            var query = base(account, accessGroup: group)
            query[kSecValueData as String] = key
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            switch SecItemAdd(query as CFDictionary, nil) {
            case errSecSuccess: return true
            case errSecDuplicateItem: return false
            default: continue
            }
        }
        return false
    }

    static func load(account: String) -> Result<Data, Failure> {
        var failure = errSecItemNotFound
        for group in [nil, AppGroup.identifier] as [String?] {
            var query = base(account, accessGroup: group)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data { return .success(data) }
            if status == errSecInteractionNotAllowed { failure = status }
        }
        return .failure(Failure(code: failure))
    }

    static func delete(account: String) {
        for group in [nil, AppGroup.identifier] as [String?] {
            SecItemDelete(base(account, accessGroup: group) as CFDictionary)
        }
    }
}

/// The files that librime's dictionary merge reads and writes, as in windows/server/Snapshots.h.
/// It merges everything that lies in `sync`, its own export included, and no key works until it is
/// done. So only what is new gets there, and only until it was merged; the own words go to `export`.
/// Several devices send at the same time, and while librime merges: one thread at a time.
enum RimeSyncFiles {
    private static let lock = NSLock()

    static let maxSnapshotCount = 64
    static let maxSnapshotTotalBytes = 44 * 1024 * 1024

    static var syncDir: URL { AppGroup.rimeUserDir.appendingPathComponent("sync", isDirectory: true) }
    /// Our own words, as of the last merge.
    static var exportDir: URL { AppGroup.rimeUserDir.appendingPathComponent("export", isDirectory: true) }
    /// What the others sent last, to tell what is new the next time.
    private static var receivedDir: URL { AppGroup.rimeUserDir.appendingPathComponent("received", isDirectory: true) }

    /// `installation_id` from installation.yaml, written by librime on deployment.
    static func installationID() -> String? {
        let url = AppGroup.rimeUserDir.appendingPathComponent("installation.yaml")
        guard var text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("installation_id:") else { continue }
            var value = String(trimmed.dropFirst("installation_id:".count))
            if let comment = value.firstIndex(of: "#") { value = String(value[..<comment]) }
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t"))
            return Member.isValidID(value) ? value : nil
        }
        return nil
    }

    /// Our own exported snapshots (bounded so the JSON frame never exceeds the 64 MB wire limit).
    static func ownSnapshots() -> [DictFile] {
        let dir = exportDir
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
        var out: [DictFile] = []
        var total = 0
        for name in names where DictFile.isValidName(name) {
            guard out.count < maxSnapshotCount else { break }
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue }
            guard total + data.count <= maxSnapshotTotalBytes else { break }
            total += data.count
            out.append(DictFile(name: name, data: data))
        }
        return out
    }

    /// What librime will merge next.
    static func others() -> [URL] {
        guard let own = installationID() else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: syncDir, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent != own }
    }

    /// The same file by file, with the sizes, for `merged`.
    static func waiting() -> [URL: Int] {
        lock.withLock {
            var out: [URL: Int] = [:]
            for folder in others() {
                for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { out[file] = size(file) }
            }
            return out
        }
    }

    /// They are in the dictionary now; merging them every time again would only take time. What came
    /// meanwhile, behind the same words or in a new file, stays for the next merge.
    static func merged(_ files: [URL: Int]) {
        lock.withLock {
            for (file, before) in files where size(file) == before { try? FileManager.default.removeItem(at: file) }
            for folder in others() { _ = rmdir(folder.path) }   // only the empty ones
        }
    }

    private static func size(_ file: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
    }

    /// Own words that librime stopped offering go into the next merge (`CloudWords.woken`).
    static func wake() {
        let name = "wanxiang.userdb.txt"
        guard let own = try? Data(contentsOf: exportDir.appendingPathComponent(name)), let woken = CloudWords.woken(own) else { return }
        let dir = syncDir.appendingPathComponent("woken", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? woken.write(to: dir.appendingPathComponent(name), options: .atomic)
    }

    /// Merging our own export into the dictionary that it came from takes long and changes nothing.
    static func beforeMerge() {
        guard let own = installationID() else { return }
        // librime notes the whole path of `sync`; on a phone set up from a backup it is another one.
        let info = AppGroup.rimeUserDir.appendingPathComponent("installation.yaml")
        if let text = try? String(contentsOf: info, encoding: .utf8), !text.contains(syncDir.path + "\"") {
            let lines = text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("sync_dir:") } + ["sync_dir: \"\(syncDir.path)\"\n"]
            try? lines.joined(separator: "\n").write(to: info, atomically: true, encoding: .utf8)
        }
        try? FileManager.default.removeItem(at: syncDir.appendingPathComponent(own, isDirectory: true))
        // A new dictionary: what the others send counts as new again.
        if !FileManager.default.fileExists(atPath: AppGroup.rimeUserDir.appendingPathComponent("wanxiang.userdb").path) {
            try? FileManager.default.removeItem(at: receivedDir)
        }
    }

    static func afterMerge() {
        let fm = FileManager.default
        guard let own = installationID() else { return }
        let dir = syncDir.appendingPathComponent(own, isDirectory: true)
        try? fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where DictFile.isValidName(name) {
            _ = rename(dir.appendingPathComponent(name).path, exportDir.appendingPathComponent(name).path)
        }
    }

    /// The rows of `data` that are not in `before`, with its head; `nil` if there are none.
    static func news(in data: Data, since before: Data) -> Data? {
        let old = Set(before.split(separator: 10))
        var out = Data(), words = false
        for line in data.split(separator: 10) {
            if line.first != UInt8(ascii: "#") {
                if old.contains(line) { continue }
                words = true
            }
            out.append(line)
            out.append(10)
        }
        return words ? out : nil
    }

    /// Stores what is new in the snapshots of another device where librime merges it from.
    static func store(_ files: [DictFile], installation: String) throws {
        guard Member.isValidID(installation), installation != installationID() else { throw SyncError.protocolError }
        guard files.count <= maxSnapshotCount else { throw SyncError.protocolError }
        lock.lock()
        defer { lock.unlock() }
        let dir = syncDir.appendingPathComponent(installation, isDirectory: true)
        let last = receivedDir.appendingPathComponent(installation, isDirectory: true)
        var total = 0
        for file in files where DictFile.isValidName(file.name) {
            total += file.data.count
            guard total <= maxSnapshotTotalBytes else { throw SyncError.protocolError }
            let known = last.appendingPathComponent(file.name)
            guard let news = news(in: file.data, since: (try? Data(contentsOf: known)) ?? Data()) else { continue }
            for folder in [dir, last] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            // Behind what was not merged yet; of two rows for a word the later one counts.
            let target = dir.appendingPathComponent(file.name)
            try (((try? Data(contentsOf: target)) ?? Data()) + news).write(to: target, options: .atomic)
            try file.data.write(to: known, options: .atomic)
        }
    }
}
