import CryptoKit
import Foundation

// The personal dictionary in cloud storage: which one, and one round of looking, merging and
// telling. docs/CLOUD.md; the Windows version is windows/server/Cloud.cpp.

/// The storage and the sync password. Paired devices share it like the AI services.
struct CloudAccount: Codable, Equatable, Sendable {
    var kind = ""                                   // "" (off), "webdav", "gdrive", "icloud"
    var modified = 0.0                              // ms; the last change counts for all devices
    var url = "", user = "", pass = ""              // webdav
    var client = "", secret = "", refresh = "", email = ""  // gdrive: the client the sign-in belongs to
    var password = ""                               // see CloudPassword

    init() {}

    private enum CodingKeys: String, CodingKey { case kind, modified, url, user, pass, client, secret, refresh, email, password }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String { String(((try? c.decode(String.self, forKey: key)) ?? "").prefix(4096)) }
        (kind, url, user, pass) = (text(.kind), text(.url), text(.user), text(.pass))
        (client, secret, refresh, email) = (text(.client), text(.secret), text(.refresh), text(.email))
        password = CloudPassword.clean(text(.password)) ?? ""
        modified = (try? c.decode(Double.self, forKey: .modified)) ?? 0
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(modified, forKey: .modified)
        for (key, text) in [(CodingKeys.url, url), (.user, user), (.pass, pass), (.client, client), (.secret, secret), (.refresh, refresh),
                            (.email, email), (.password, password)] where !text.isEmpty { try c.encode(text, forKey: key) }
    }

    /// Off, or complete.
    var isValid: Bool {
        switch kind {
        case "": return true
        case "webdav": return !password.isEmpty && AiURL.problem(url) == nil
        case "gdrive": return !password.isEmpty && !refresh.isEmpty && !client.isEmpty
        case "icloud": return !password.isEmpty
        default: return false
        }
    }

    /// What is known of one place says nothing about another.
    var place: String {
        SHA256.hash(data: Data([kind, url, user, email, password].joined(separator: "\n").utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

struct CloudData: Codable, Equatable, Sendable {
    var id = ""             // names the files of this device
    var isOn = true         // on this device
    var account = CloudAccount()

    var isActive: Bool { isOn && !account.kind.isEmpty && !id.isEmpty }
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

    /// From a paired device.
    static func merge(_ account: CloudAccount?) {
        guard let account, account.isValid else { return }
        update {
            guard account.modified > $0.account.modified, account.modified < SyncClient.nowMs + 24 * 3600 * 1000 else { return }
            $0.account = account
        }
    }

    /// For the paired devices. nil: there never was one.
    static var shared: CloudAccount? {
        let account = load().account
        return account.modified > 0 ? account : nil
    }
}

/// What this device remembers of the storage. Written by the keyboard; the app only shows it.
struct CloudMemory: Codable, Equatable, Sendable {
    struct Device: Codable, Equatable, Sendable { var name: String; var time: Double }

    var account = ""                        // CloudAccount.place and the own id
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

    private static var stateURL: URL { AppGroup.cloudDir.appendingPathComponent("state.json") }
    private static var knownURL: URL { AppGroup.cloudDir.appendingPathComponent("known.bin") }
    private static var mineURL: URL { AppGroup.cloudDir.appendingPathComponent("mine.txt") }

    static func load() -> CloudMemory {
        (try? Data(contentsOf: stateURL)).flatMap { try? JSONDecoder().decode(CloudMemory.self, from: $0) } ?? CloudMemory()
    }

    func save() { Self.write(try? JSONEncoder().encode(self), to: Self.stateURL) }

    static func known() -> CloudKnown { (try? Data(contentsOf: knownURL)).flatMap(CloudKnown.init) ?? CloudKnown() }
    static func mine() -> CloudWords { (try? Data(contentsOf: mineURL)).flatMap(CloudWords.init(written:)) ?? CloudWords() }
    static func save(known: CloudKnown, mine: CloudWords) {
        write(mine.written(), to: mineURL)
        write(known.data, to: knownURL)
    }
    static var hasKnown: Bool { FileManager.default.fileExists(atPath: knownURL.path) }

    static func forget() {
        for url in [knownURL, mineURL] { try? FileManager.default.removeItem(at: url) }
    }

    private static func write(_ data: Data?, to url: URL) {
        try? FileManager.default.createDirectory(at: AppGroup.cloudDir, withIntermediateDirectories: true)
        try? data?.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// One look at the storage, in the process that has librime open.
struct CloudRound: Sendable {
    let data: CloudData
    let drive: any CloudDrive
    /// Lets librime merge what lies in its sync folder and export the own words.
    let merge: @MainActor @Sendable () async -> Bool

    private static let snapshot = "wanxiang.userdb.txt"

    /// `words`: something was typed here since the last time.
    func run(words asked: Bool) async throws {
        var memory = CloudMemory.load()
        let place = data.id + data.account.place
        if memory.account != place {
            memory = CloudMemory()
            memory.account = place
            CloudMemory.forget()
        }
        let (all, fresh) = (data.id + ".all.ayw", data.id + ".new.ayw")
        let files = try await drive.list()
        func has(_ name: String) -> Bool { files.contains { $0.name == name } }
        if !has(all) { memory.uploaded = false }   // somebody emptied the folder
        let first = !memory.uploaded
        // Once a day even if nothing seems to have changed: a keyboard may end at any moment.
        let words = asked || memory.words || first || SyncClient.nowMs - memory.exported > 24 * 3600 * 1000

        // The own files matter when this device has forgotten what is in them.
        let forgot = !CloudMemory.hasKnown
        var known = CloudKnown(), hasRead = false
        var incoming: [(entry: CloudEntry, words: CloudWords, news: [CloudRow])] = []
        var later: String?
        for entry in files where memory.tags[entry.name] != entry.tag && memory.strangers[entry.name] != entry.tag {
            let own = entry.device == data.id
            if own && !forgot { continue }
            let sealed: Data
            do {
                sealed = try await drive.get(entry)
            } catch let problem as CloudProblem {
                if problem.code == "gone" { continue }
                if own { throw problem }   // it must not be written over before it was read
                later = problem.code
                continue
            }
            switch CloudSeal.open(sealed, password: data.account.password, name: entry.name) {
            case .otherPassword:
                if !own { memory.strangers[entry.name] = entry.tag }
            case .damaged:
                later = "damaged"   // half-written; it is read again next time
            case .opened(let payload):
                guard let words = CloudPack.unsqueeze(payload).flatMap(CloudWords.init(written:)) else {
                    later = "damaged"
                    continue
                }
                if !hasRead { (known, hasRead) = (CloudMemory.known(), true) }
                memory.strangers[entry.name] = nil
                if !own { memory.devices[entry.device] = .init(name: words.name, time: max(words.time, memory.devices[entry.device]?.time ?? 0)) }
                incoming.append((entry, words, words.news(against: known)))
            }
        }
        memory.strangers = memory.strangers.filter { has($0.key) }
        memory.devices = memory.devices.filter { device in files.contains { $0.device == device.key } }

        let news = incoming.contains { !$0.news.isEmpty }
        var own = CloudWords()
        if news || words {
            Self.clean()
            defer { Self.clean() }
            for one in incoming where !one.news.isEmpty {
                var some = CloudWords()
                (some.tick, some.rows) = (one.words.tick, one.news)
                let folder = RimeSyncFiles.syncDir.appendingPathComponent("cloud-" + one.entry.name.prefix(20), isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try some.snapshot(from: one.entry.device).write(to: folder.appendingPathComponent(Self.snapshot))
                } catch { throw CloudProblem("disk") }
            }
            guard await merge(), let me = RimeSyncFiles.installationID(),
                  let text = try? Data(contentsOf: RimeSyncFiles.syncDir.appendingPathComponent(me).appendingPathComponent(Self.snapshot)),
                  let mine = CloudWords(snapshot: text) else { throw CloudProblem("engine") }
            own = mine
        }
        if !hasRead, words || !incoming.isEmpty { known = CloudMemory.known() }
        for one in incoming {
            known.remember(one.words.rows)
            memory.tags[one.entry.name] = one.entry.tag
        }

        if news || words {
            // The dictionary here was lost or started anew: the storage has more than there is here.
            if memory.count > 200, own.rows.count < memory.count / 2 {
                var empty = CloudMemory()
                (empty.account, empty.devices) = (place, memory.devices)
                CloudMemory.forget()
                empty.save()
                throw CloudProblem("again")
            }
            (own.name, own.time) = (SyncStore.load().deviceName, SyncClient.nowMs)
            let changed = own.changed(against: known)
            var mine = CloudMemory.mine()
            if first || !changed.isEmpty {
                let before = mine
                (mine.name, mine.time) = (own.name, own.time)
                mine.overlay(changed, tick: own.tick)
                if first || mine.rows.count > max(1000, own.rows.count / 4) {
                    try await put(all, own.full(with: before, changed))
                    memory.uploaded = true
                    mine.rows = []
                    // The words are in `.all` now, whatever becomes of this one.
                    known.remember(changed)
                    CloudMemory.save(known: known, mine: mine)
                    memory.save()
                    if has(fresh) { try await put(fresh, mine) }
                } else {
                    try await put(fresh, mine)
                    known.remember(changed)
                }
            }
            CloudMemory.save(known: known, mine: mine)
            (memory.count, memory.exported) = (own.rows.count, own.time)
            memory.words = false
        } else if !incoming.isEmpty {
            CloudMemory.save(known: known, mine: CloudMemory.mine())
        }
        memory.lastSync = SyncClient.nowMs
        memory.problem = nil
        memory.viaApp = (drive as? ICloudDrive)?.isMirror ?? false
        memory.save()
        if let later { throw CloudProblem(later) }
    }

    private func put(_ name: String, _ words: CloudWords) async throws {
        guard let sealed = CloudSeal.seal(CloudPack.squeeze(words.written()), password: data.account.password, name: name) else { throw CloudProblem("engine") }
        try await drive.put(name, sealed)
    }

    /// What lies there for librime, also from a round that did not come to its end.
    private static func clean() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: RimeSyncFiles.syncDir.path)) ?? [] where name.hasPrefix("cloud-") {
            try? fm.removeItem(at: RimeSyncFiles.syncDir.appendingPathComponent(name))
        }
    }
}

/// Connecting, in the app.
enum CloudSetup {
    enum Answer: Equatable, Sendable {
        case connected
        /// There are words already, written with a password this device does not know.
        case needsPassword
    }

    static func connect(_ account: CloudAccount, typed: String = "") async throws -> Answer {
        var account = account
        let before = CloudStore.load()
        if account.kind == "webdav" {
            account.url = account.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !account.url.contains("://") { account.url = "https://" + account.url }
            guard AiURL.host(account.url) != nil else { throw CloudProblem("url") }
            if AiURL.problem(account.url) != nil { throw CloudProblem(account.url.lowercased().hasPrefix("http:") ? "insecure" : "url") }
            guard !account.user.isEmpty, !account.pass.isEmpty else { throw CloudProblem("auth") }
        }
        let wanted = CloudPassword.clean(typed)
        if !typed.isEmpty, wanted == nil { throw CloudProblem("password-typo") }
        guard let drive = account.open() else { throw CloudProblem("server") }
        var files = try await drive.list()
        if files.isEmpty { files = try await drive.list() }   // the folder may just have been made
        files.removeAll { $0.device == before.id }
        if files.isEmpty {
            account.password = wanted ?? (before.account.password.isEmpty ? newPassword() : before.account.password)
        } else {
            account.password = ""
            var (hasRead, problem): (Bool, any Error) = (false, CloudProblem("server"))
            for entry in files {
                do {
                    let sealed = try await drive.get(entry)
                    hasRead = true
                    if let one = wanted ?? before.account.password as String?, !one.isEmpty,
                       case .opened = CloudSeal.open(sealed, password: one, name: entry.name) {
                        account.password = one
                        break
                    }
                } catch { problem = error }
            }
            guard hasRead else { throw problem }
            if account.password.isEmpty {
                if wanted != nil { throw CloudProblem("password") }
                return .needsPassword
            }
        }
        take(account)
        return .connected
    }

    /// Without the old password: the words in the storage go, every device brings its own again.
    static func startAgain(_ account: CloudAccount) async throws {
        guard let drive = account.open() else { throw CloudProblem("server") }
        for entry in try await drive.list() {
            do { try await drive.remove(entry) } catch CloudProblem("gone") {}
        }
        var account = account
        account.password = newPassword()
        take(account)
    }

    /// Off, on the paired devices too. The files stay.
    static func disconnect() async {
        let old = CloudStore.load().account
        take(CloudAccount())
        if old.kind == "gdrive" { await GoogleDrive.revoke(old) }
    }

    private static func take(_ account: CloudAccount) {
        CloudStore.update {
            let last = $0.account.modified
            $0.account = account
            $0.account.modified = max(SyncClient.nowMs, last + 1)
            $0.isOn = true
        }
    }

    private static func newPassword() -> String { CloudPassword.make((0..<CloudPassword.length).map { _ in UInt8.random(in: 0...255) }) }
}

func ~= (pattern: CloudProblem, error: any Error) -> Bool { error as? CloudProblem == pattern }
