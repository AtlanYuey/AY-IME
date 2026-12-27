import CryptoKit
import Foundation
import Security

// LAN sync with the Windows edition. Protocol: docs/SYNC.md.

enum SyncError: LocalizedError, Equatable {
    case notPaired
    case unreachable
    case rejected(String)
    case server(String)
    case message(String)       // in words, from the computer
    case protocolError
    case closed

    var errorDescription: String? {
        switch self {
        case .notPaired: return "还没有与电脑配对"
        case .unreachable: return "找不到电脑。请确认电脑已开机、打开了局域网同步，并与这台设备连接同一个 Wi-Fi。"
        case .rejected("unpaired"): return "电脑已移除这台设备，请重新配对"
        case .rejected("no-pairing"): return "二维码已失效，请在电脑上重新生成"
        case .rejected("busy"): return "电脑暂时拒绝连接，请稍后再试"
        case .rejected(let code): return "电脑拒绝了连接（\(code)）"
        case .server("disabled"): return "电脑上关闭了这项同步"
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

struct SyncRequest: Encodable, Sendable {
    var op: String
    var name: String?
    var after: Double?
    var text: String?
    var installation: String?
    var files: [DictFile]?
    var services: [AiService]?
    var prefs: AiPrefs?
    var service: String?
    var target: String?
}

struct SyncResponse: Decodable, Sendable {
    var ok: Bool?
    var error: String?
    var message: String?
    var text: String?
    var ai: Bool?
    var services: [AiService]?
    var prefs: AiPrefs?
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
}

struct ClipItem: Codable, Hashable, Sendable {
    var seq: Double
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

/// `ayime://pair?v=1&id=…&n=…&sn=…&a=…&p=…&s=…` from the QR code on the computer.
struct PairingLink: Equatable, Sendable {
    let computerID: String
    let name: String
    let serviceName: String
    let addresses: [String]
    let port: UInt16
    let secret: Data

    init?(url: URL) {
        guard url.scheme?.lowercased() == "ayime", url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        var q: [String: String] = [:]
        for item in items { q[item.name] = item.value ?? "" }
        guard q["v"] == "1", let id = q["id"], SyncStore.isValidID(id),
              let portText = q["p"], let port = UInt16(portText), port > 0,
              let secretText = q["s"], let secret = SyncCrypto.base64URLDecode(secretText), secret.count == 32
        else { return nil }
        computerID = id
        let rawName = (q["n"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        name = rawName.isEmpty ? "电脑" : String(rawName.prefix(40))
        serviceName = Self.truncateUTF8(q["sn"] ?? "", maxBytes: 63)
        addresses = (q["a"] ?? "").split(separator: ",").map(String.init).filter(Self.isIPv4).prefix(4).map { $0 }
        self.port = port
        self.secret = secret
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(part.count > 1 && part.first == "0") else { return false }
            return UInt8(part) != nil
        }
    }

    static func truncateUTF8(_ s: String, maxBytes: Int) -> String {
        guard s.utf8.count > maxBytes else { return s }
        var out = ""
        var bytes = 0
        for ch in s {
            let n = ch.utf8.count
            if bytes + n > maxBytes { break }
            out.append(ch)
            bytes += n
        }
        return out
    }
}

// MARK: - stored state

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
    var computer: PairedComputer?
    var lastContact: Double = 0
    var lastClipSeq: Double = 0        // newest computer clipboard item already offered
    var lastDictSync: Double = 0
    var lastDictError: String?
    var ownWords: Int?                 // personal words at the last merge: here …
    var computerWords: Int?            // … and on the computer
    var dictSyncRequested = false      // the app asked the keyboard to sync on its next appearance
    /// Only used when the keychain is not available (e.g. a build without the keychain entitlement).
    var fallbackKey: Data?
}

enum SyncStore {
    static let maxClipboardBytes = 1024 * 1024

    // The app and the keyboard are separate processes; every write replaces the
    // file atomically and is preceded by a fresh read.
    static var url: URL { AppGroup.root.appendingPathComponent("sync.json") }

    static func isValidID(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    static func load() -> SyncState {
        var state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? SyncState()
        if !isValidID(state.deviceID) {
            state.deviceID = UUID().uuidString.lowercased()
            write(state)
        }
        return state
    }

    static func update(_ change: (inout SyncState) -> Void) {
        var state = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? SyncState()
        if !isValidID(state.deviceID) { state.deviceID = UUID().uuidString.lowercased() }
        change(&state)
        write(state)
    }

    private static func write(_ state: SyncState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: key

    static func saveKey(_ key: Data, for computerID: String) {
        if SyncKeychain.save(key, account: computerID) {
            update { $0.fallbackKey = nil }
        } else {
            update { $0.fallbackKey = key }
        }
    }

    static func key(for computerID: String) -> Data? {
        SyncKeychain.load(account: computerID) ?? load().fallbackKey
    }

    static func forget() {
        let state = load()
        if let id = state.computer?.id { SyncKeychain.delete(account: id) }
        update {
            $0.computer = nil
            $0.fallbackKey = nil
            $0.lastClipSeq = 0
            $0.lastDictSync = 0
            $0.lastDictError = nil
            $0.ownWords = nil
            $0.computerWords = nil
            $0.dictSyncRequested = false
        }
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

    static func save(_ key: Data, account: String) -> Bool {
        delete(account: account)
        // Default group first (uses the first entry of keychain-access-groups, shared
        // by both the app and the keyboard); fall back to the App Group ID if needed.
        for group in [nil, AppGroup.identifier] as [String?] {
            var query = base(account, accessGroup: group)
            query[kSecValueData as String] = key
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(query as CFDictionary, nil) == errSecSuccess { return true }
        }
        return false
    }

    static func load(account: String) -> Data? {
        for group in [nil, AppGroup.identifier] as [String?] {
            var query = base(account, accessGroup: group)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
                return data
            }
        }
        return nil
    }

    static func delete(account: String) {
        for group in [nil, AppGroup.identifier] as [String?] {
            SecItemDelete(base(account, accessGroup: group) as CFDictionary)
        }
    }
}

/// Rime's own sync folders (librime `sync_user_data`).
enum RimeSyncFiles {
    static let maxSnapshotCount = 64
    static let maxSnapshotTotalBytes = 44 * 1024 * 1024

    static var syncDir: URL { AppGroup.rimeUserDir.appendingPathComponent("sync", isDirectory: true) }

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
            return SyncStore.isValidID(value) ? value : nil
        }
        return nil
    }

    /// Our own exported snapshots (bounded so the JSON frame never exceeds the 64 MB wire limit).
    static func ownSnapshots() -> [DictFile] {
        guard let id = installationID() else { return [] }
        let dir = syncDir.appendingPathComponent(id, isDirectory: true)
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

    /// Stores the computer's snapshots where librime merges them from.
    static func store(_ files: [DictFile], installation: String) throws {
        guard SyncStore.isValidID(installation), installation != installationID() else { throw SyncError.protocolError }
        guard files.count <= maxSnapshotCount else { throw SyncError.protocolError }
        let dir = syncDir.appendingPathComponent(installation, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var total = 0
        for file in files where DictFile.isValidName(file.name) {
            total += file.data.count
            guard total <= maxSnapshotTotalBytes else { throw SyncError.protocolError }
            try file.data.write(to: dir.appendingPathComponent(file.name), options: .atomic)
        }
    }
}
