import CryptoKit
import Foundation

// What belongs to a person in cloud storage: which places there are, and what this device remembers
// of each. docs/CLOUD.md; the Windows version is windows/server/Cloud.cpp.

/// One storage and the sync password there. All devices use the same ones.
struct CloudAccount: Codable, Equatable, Sendable {
    var kind = ""                                   // "webdav", "gdrive", "icloud"; "": nothing, from earlier versions
    var modified = 0.0                              // ms; the last change counts for all devices
    var url = "", user = "", pass = ""              // webdav
    var client = "", secret = "", refresh = "", email = ""  // gdrive: the client the sign-in belongs to
    var password = ""                               // see CloudPassword
    var deleted = false                             // disconnected: the other devices have to hear of it

    init() {}
    init(_ kind: String) { self.kind = kind }

    private enum CodingKeys: String, CodingKey { case kind, modified, url, user, pass, client, secret, refresh, email, password, deleted }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { String(((try? c.decode(String.self, forKey: key)) ?? "").prefix(4096)) }
        (kind, url, user, pass) = (text(.kind), text(.url), text(.user), text(.pass))
        (client, secret, refresh, email) = (text(.client), text(.secret), text(.refresh), text(.email))
        password = CloudPassword.clean(text(.password)) ?? ""
        modified = (try? c.decode(Double.self, forKey: .modified)) ?? 0
        deleted = (try? c.decode(Bool.self, forKey: .deleted)) ?? false
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(modified, forKey: .modified)
        for (key, text) in [(CodingKeys.url, url), (.user, user), (.pass, pass), (.client, client), (.secret, secret), (.refresh, refresh),
                            (.email, email), (.password, password)] where !text.isEmpty { try c.encode(text, forKey: key) }
        if deleted { try c.encode(true, forKey: .deleted) }
    }

    var isValid: Bool {
        switch kind {
        case "webdav": return deleted || (!password.isEmpty && AiURL.problem(url) == nil)
        case "gdrive": return deleted || (!password.isEmpty && !refresh.isEmpty && !client.isEmpty)
        case "icloud": return deleted || !password.isEmpty
        default: return false
        }
    }

    private static func hash(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The same storage, whatever its password is by now. Names the folder with the notes on it.
    var slot: String {
        var address = url.lowercased()
        while address.hasSuffix("/") { address.removeLast() }
        return Self.hash([kind, address, user, email.lowercased()])
    }

    /// What is known of one place says nothing about another, nor about the same one with a new password.
    var place: String { Self.hash([kind, url, user, email, password]) }

    /// Disconnected at `time`.
    func gone(_ time: Double) -> CloudAccount {
        var marker = CloudAccount(kind)
        (marker.url, marker.user, marker.email, marker.modified, marker.deleted) = (url, user, email, max(time, modified + 1), true)
        return marker
    }
}

struct CloudData: Codable, Equatable, Sendable {
    static let limit = 16

    var id = ""                         // names the files of this device
    var accounts: [CloudAccount] = []   // also the disconnected ones
    var off: Set<String> = []           // not used on this device

    var live: [CloudAccount] { accounts.filter { !$0.deleted } }
    /// Those that this device looks after.
    var active: [CloudAccount] { id.isEmpty ? [] : live.filter { !off.contains($0.slot) } }
    subscript(_ slot: String) -> CloudAccount? { accounts.first { $0.slot == slot } }

    init() {}

    private enum CodingKeys: String, CodingKey { case id, accounts, off, account, isOn }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        accounts = (try? c.decode([CloudAccount].self, forKey: .accounts)) ?? []
        off = (try? c.decode(Set<String>.self, forKey: .off)) ?? []
        // Earlier versions had a single one.
        if accounts.isEmpty, let one = try? c.decode(CloudAccount.self, forKey: .account), one.isValid {
            accounts = [one]
            if (try? c.decode(Bool.self, forKey: .isOn)) == false { off = [one.slot] }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(accounts, forKey: .accounts)
        try c.encode(off, forKey: .off)
    }

    mutating func put(_ account: CloudAccount) {
        if let i = accounts.firstIndex(where: { $0.slot == account.slot }) { accounts[i] = account } else { accounts.append(account) }
    }

    /// From another device: for each storage the last change counts.
    mutating func merge(_ heard: [CloudAccount], now: Double) {
        for account in heard where account.isValid && account.modified > 0 && account.modified < now + 24 * 3600 * 1000 {
            if let known = self[account.slot] { if account.modified <= known.modified { continue } } else if accounts.count >= Self.limit { continue }
            put(account)
        }
    }
}

enum CloudStore {
    private static let file = KeychainFile(service: "com.atlanyuey.ayime.cloud", account: "data", fallback: "cloud.json")
    private static let lock = NSRecursiveLock()

    static func load() -> CloudData {
        file.read().flatMap { try? JSONDecoder().decode(CloudData.self, from: $0) } ?? CloudData()
    }

    @discardableResult
    static func update(_ change: (inout CloudData) -> Void) -> CloudData {
        lock.lock()
        defer { lock.unlock() }
        let before = load()
        var value = before
        change(&value)
        guard value != before else { return value }
        // Not restored with a backup: a second phone never writes the files of the first.
        if value.id.isEmpty { value.id = (0..<8).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }
        if let data = try? JSONEncoder().encode(value) { file.write(data) }
        CrossProcessNotification.cloudChanged.post()
        return value
    }

    /// From another device. `old`: from a version that knows only one storage.
    static func merge(_ accounts: [CloudAccount]?, old: CloudAccount? = nil) {
        guard let heard = accounts ?? old.map({ [$0] }), !heard.isEmpty else { return }
        update { $0.merge(heard, now: SyncClient.nowMs) }
    }

    /// For a device with such a version: the one connected last.
    static func single(of accounts: [CloudAccount]) -> CloudAccount? { accounts.filter { !$0.deleted }.max { $0.modified < $1.modified } }
}

/// What this device remembers of one storage. Written by the keyboard; the app only shows it.
struct CloudMemory: Codable, Equatable, Sendable {
    struct Device: Codable, Equatable, Sendable { var name: String; var time: Double }

    var account = ""                        // the own id and CloudAccount.place
    var tags: [String: String] = [:]        // files as last read
    var strangers: [String: String] = [:]   // written with another password
    var devices: [String: Device] = [:]
    var count = 0                           // own words at the last look
    var uploaded = false
    var words = false                       // typed here and not told yet
    var exported = 0.0                      // when the own words were last compared
    var lastSync = 0.0                      // ms
    var problem: String?
    var viaApp = false                      // iCloud: the keyboard is not let in, the app passes the files on
}

/// The folder with what is known of one storage.
struct CloudNotes: Sendable {
    let dir: URL

    init(_ account: CloudAccount) { dir = AppGroup.cloudDir.appendingPathComponent(account.slot, isDirectory: true) }

    private func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

    func load() -> CloudMemory {
        (try? Data(contentsOf: url("state.json"))).flatMap { try? JSONDecoder().decode(CloudMemory.self, from: $0) } ?? CloudMemory()
    }
    func save(_ memory: CloudMemory) { write(try? JSONEncoder().encode(memory), to: "state.json") }

    /// The configurations of the other devices as last read, and the own one as last told. A file of
    /// its own, because the app writes it as well.
    struct Config: Codable, Equatable, Sendable { var account = ""; var tags: [String: String] = [:]; var told = "" }
    func config() -> Config { (try? Data(contentsOf: url("config.json"))).flatMap { try? JSONDecoder().decode(Config.self, from: $0) } ?? Config() }
    func save(_ config: Config) { write(try? JSONEncoder().encode(config), to: "config.json") }

    func known() -> CloudKnown { (try? Data(contentsOf: url("known.bin"))).flatMap(CloudKnown.init) ?? CloudKnown() }
    func mine() -> CloudWords { (try? Data(contentsOf: url("mine.txt"))).flatMap(CloudWords.init(written:)) ?? CloudWords() }
    func save(known: CloudKnown, mine: CloudWords) {
        write(mine.written(), to: "mine.txt")
        write(known.data, to: "known.bin")
    }
    var hasKnown: Bool { FileManager.default.fileExists(atPath: url("known.bin").path) }

    func forget() {
        for name in ["known.bin", "mine.txt"] { try? FileManager.default.removeItem(at: url(name)) }
    }

    private func write(_ data: Data?, to name: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data?.write(to: url(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Notes on a storage that is gone go too. Those of earlier versions, with a single storage, lay
    /// in the folder itself.
    static func tidy(_ data: CloudData) {
        let fm = FileManager.default, root = AppGroup.cloudDir
        let old = root.appendingPathComponent("state.json")
        if let content = try? Data(contentsOf: old) {
            var memory = (try? JSONDecoder().decode(CloudMemory.self, from: content)) ?? CloudMemory()
            // The place was written out in full then.
            if let one = data.live.first(where: { memory.account.hasPrefix(data.id + $0.place) }), !fm.fileExists(atPath: CloudNotes(one).dir.path) {
                let notes = CloudNotes(one)
                memory.account = data.id + one.place
                notes.save(memory)
                for name in ["known.bin", "mine.txt"] { try? fm.moveItem(at: root.appendingPathComponent(name), to: notes.url(name)) }
            }
            for name in ["state.json", "known.bin", "mine.txt"] { try? fm.removeItem(at: root.appendingPathComponent(name)) }
        }
        let wanted = Set(data.live.map(\.slot))
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where name.count == 16 && name.allSatisfy(\.isHexDigit) && !wanted.contains(name) {
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
    }
}

