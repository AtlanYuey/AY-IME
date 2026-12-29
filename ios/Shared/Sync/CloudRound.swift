import Foundation

// One round of looking, merging and telling (docs/CLOUD.md). The same as windows/server/Cloud.cpp.

/// One look at the storage, in the process that has librime open.
struct CloudRound: Sendable {
    let id: String
    let account: CloudAccount
    let drive: any CloudDrive
    /// Lets librime merge what lies in its sync folder and export the own words. `false`: nothing
    /// lies there, an export that is still true will do.
    let merge: @MainActor @Sendable (Bool) async -> Bool

    private static let snapshot = "wanxiang.userdb.txt"

    /// `words`: something was typed here since the last time. Returns whether words came from the
    /// storage: the other storages have to hear of them.
    func run(words asked: Bool) async throws -> Bool {
        let notes = CloudNotes(account), listed = try await drive.list()
        // Before the words, which wait until nobody types.
        try await CloudConfigRound(id: id, account: account, drive: drive).run(listed)
        try Task.checkCancellation()

        var memory = notes.load()
        let place = id + account.place
        if memory.account != place {
            memory = CloudMemory()
            memory.account = place
            notes.forget()
        }
        let (all, fresh) = (id + ".all.ayw", id + ".new.ayw")
        let files = listed.filter { !$0.isConfig }
        func has(_ name: String) -> Bool { files.contains { $0.name == name } }
        if !has(all) { memory.uploaded = false }   // somebody emptied the folder
        let first = !memory.uploaded
        // Once a day even if nothing seems to have changed: a keyboard may end at any moment.
        let words = asked || memory.words || first || SyncClient.nowMs - memory.exported > 24 * 3600 * 1000

        // The own files matter when this device has forgotten what is in them.
        let forgot = !notes.hasKnown
        var known = CloudKnown(), hasRead = false
        var incoming: [(entry: CloudEntry, words: CloudWords, news: [CloudRow])] = []
        var later: String?
        for entry in files where memory.tags[entry.name] != entry.tag && memory.strangers[entry.name] != entry.tag {
            let own = entry.device == id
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
            switch CloudSeal.open(sealed, password: account.password, name: entry.name) {
            case .otherPassword:
                if !own { memory.strangers[entry.name] = entry.tag }
            case .damaged:
                later = "damaged"   // half-written; it is read again next time
            case .opened(let payload):
                guard let words = CloudPack.unsqueeze(payload).flatMap(CloudWords.init(written:)) else {
                    later = "damaged"
                    continue
                }
                if !hasRead { (known, hasRead) = (notes.known(), true) }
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
            guard await merge(news), let me = RimeSyncFiles.installationID(),
                  let text = try? Data(contentsOf: RimeSyncFiles.syncDir.appendingPathComponent(me).appendingPathComponent(Self.snapshot)),
                  let mine = CloudWords(snapshot: text) else { throw CloudProblem("engine") }
            own = mine
        }
        if !hasRead, words || !incoming.isEmpty { known = notes.known() }
        for one in incoming {
            known.remember(one.words.rows)
            memory.tags[one.entry.name] = one.entry.tag
        }

        if news || words {
            // The dictionary here was lost or started anew: the storage has more than there is here.
            if memory.count > 200, own.rows.count < memory.count / 2 {
                var empty = CloudMemory()
                (empty.account, empty.devices) = (place, memory.devices)
                notes.forget()
                notes.save(empty)
                throw CloudProblem("again")
            }
            (own.name, own.time) = (SyncStore.load().deviceName, SyncClient.nowMs)
            let changed = own.changed(against: known)
            var mine = notes.mine()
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
                    notes.save(known: known, mine: mine)
                    notes.save(memory)
                    if has(fresh) { try await put(fresh, mine) }
                } else {
                    try await put(fresh, mine)
                    known.remember(changed)
                }
            }
            notes.save(known: known, mine: mine)
            (memory.count, memory.exported) = (own.rows.count, own.time)
            memory.words = false
        } else if !incoming.isEmpty {
            notes.save(known: known, mine: notes.mine())
        }
        memory.lastSync = SyncClient.nowMs
        memory.problem = nil
        memory.viaApp = (drive as? ICloudDrive)?.isMirror ?? false
        notes.save(memory)
        if let later { throw CloudProblem(later) }
        return news
    }

    private func put(_ name: String, _ words: CloudWords) async throws {
        guard let sealed = CloudSeal.seal(CloudPack.squeeze(words.written()), password: account.password, name: name) else { throw CloudProblem("engine") }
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
        if account.kind == "webdav" {
            account.url = account.url.trimmingCharacters(in: .whitespacesAndNewlines)
            if !account.url.contains("://") { account.url = "https://" + account.url }
            guard AiURL.host(account.url) != nil else { throw CloudProblem("url") }
            if AiURL.problem(account.url) != nil { throw CloudProblem(account.url.lowercased().hasPrefix("http:") ? "insecure" : "url") }
            guard !account.user.isEmpty, !account.pass.isEmpty else { throw CloudProblem("auth") }
        }
        let wanted = CloudPassword.clean(typed)
        if !typed.isEmpty, wanted == nil { throw CloudProblem("password-typo") }
        // One password for everything is enough: a new storage gets that of the others.
        let before = CloudStore.load()
        let known = ([before[account.slot]].compactMap { $0 } + before.live.sorted { $0.modified > $1.modified }).map(\.password).filter { !$0.isEmpty }
        guard let drive = account.open() else { throw CloudProblem("server") }
        var files = try await drive.list()
        if files.isEmpty { files = try await drive.list() }   // the folder may just have been made
        files.removeAll { $0.device == before.id }
        if files.isEmpty {
            account.password = wanted ?? known.first ?? newPassword()
        } else {
            account.password = ""
            var (hasRead, problem): (Bool, any Error) = (false, CloudProblem("server"))
            for entry in files where account.password.isEmpty {
                do {
                    let sealed = try await drive.get(entry)
                    hasRead = true
                    for one in wanted.map({ [$0] }) ?? known {
                        if case .opened = CloudSeal.open(sealed, password: one, name: entry.name) { account.password = one }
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

    /// Without the old password: what is in the storage goes, every device brings its own again.
    static func startAgain(_ account: CloudAccount) async throws {
        guard let drive = account.open() else { throw CloudProblem("server") }
        for entry in try await drive.list() {
            do { try await drive.remove(entry) } catch CloudProblem("gone") {}
        }
        var account = account
        account.password = newPassword()
        take(account)
    }

    /// Off, on the other devices too. The files stay. What is returned does the rest: the others hear
    /// of it through the storage itself, too.
    static func disconnect(_ slot: String) -> (@Sendable () async -> Void)? {
        guard let old = CloudStore.load()[slot], !old.deleted else { return nil }
        let isShared = !CloudNotes(old).load().devices.isEmpty
        let id = CloudStore.update { $0.put(old.gone(SyncClient.nowMs)) }.id
        return {
            if isShared {
                if let drive = old.open() { await CloudConfigRound(id: id, account: old, drive: drive).farewell() }
            } else if old.kind == "gdrive" {
                await GoogleDrive.revoke(old)   // with the same sign-in the others read the last word
            }
        }
    }

    private static func take(_ account: CloudAccount) {
        CloudStore.update {
            var account = account
            account.modified = max(SyncClient.nowMs, ($0[account.slot]?.modified ?? 0) + 1)
            $0.put(account)
            $0.off.remove(account.slot)
        }
        SyncStore.update { $0.staysOut = false }
    }

    private static func newPassword() -> String { CloudPassword.make((0..<CloudPassword.length).map { _ in UInt8.random(in: 0...255) }) }
}

func ~= (pattern: CloudProblem, error: any Error) -> Bool { error as? CloudProblem == pattern }
