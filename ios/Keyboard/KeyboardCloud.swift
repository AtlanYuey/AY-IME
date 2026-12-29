import QuartzCore
import UIKit

/// When the keyboard looks into the cloud storages: as soon as it appears and every half minute
/// while it is in use. New words go up in a pause and once more when the keyboard goes away. Every
/// storage has its own times; one that does not answer holds nobody up for long.
@MainActor
final class KeyboardCloud {
    /// One for all keyboards of the process, like the engine.
    static let shared = KeyboardCloud()

    /// Seconds since the last key.
    private var pause: Double { KeyboardEngine.shared.user?.pause ?? .infinity }

    private struct Place {
        var account: CloudAccount
        var drive: (any CloudDrive)?    // Google's keeps the pass that is good for an hour
        /// Typed here, or heard from another storage, and not told there yet.
        var hasWords = false
        var nextLook = 0.0, nextTelling = 0.0, failures = 0
    }

    private var id = ""
    private var places: [Place] = []
    private var isVisible = false, isBusy = false
    /// The export of the own words is of now.
    private var isExported = false
    private var task: Task<Void, Never>?

    private init() {
        for change in [CrossProcessNotification.cloudChanged, .settingsChanged, .aiChanged, .devicesChanged] {
            DarwinNotificationBridge.observe(change)
            NotificationCenter.default.addObserver(self, selector: change == .cloudChanged ? #selector(accountsChanged) : #selector(setupChanged),
                                                   name: change.name, object: nil)
        }
    }

    func appeared(hasAccess: Bool) {
        isVisible = hasAccess
        guard hasAccess else { return }
        take(CloudStore.load())
        for i in places.indices where places[i].failures == 0 { places[i].nextLook = 0 }
        if task == nil { task = Task { [weak self] in await self?.work() } }
    }

    func disappeared() {
        guard isVisible else { return }
        isVisible = false
        guard isBusy || places.contains(where: \.hasWords), let task else { return }
        // iOS stops a keyboard soon after it is gone, unless it says that it has something to finish.
        let done = DispatchSemaphore(value: 0)
        Task {
            await task.value
            done.signal()
        }
        ProcessInfo.processInfo.performExpiringActivity(withReason: "personal words") { expired in
            if expired {
                task.cancel()
                done.signal()
            } else {
                _ = done.wait(timeout: .now() + 25)
            }
        }
    }

    /// The dictionary changed here.
    func changed() {
        isExported = false
        for i in places.indices { places[i].hasWords = true }
    }

    @objc private func accountsChanged() {
        guard isVisible else { return }
        take(CloudStore.load())
        setupChanged()
    }

    /// Something that the other devices take over; a slider changes many times in a row.
    @objc private func setupChanged() {
        let soon = CACurrentMediaTime() + 4
        for i in places.indices where places[i].failures == 0 { places[i].nextLook = min(places[i].nextLook, soon) }
    }

    private func take(_ data: CloudData) {
        CloudNotes.tidy(data)
        id = data.id
        places = data.active.map { account in
            guard let old = places.first(where: { $0.account.slot == account.slot }) else { return Place(account: account) }
            if old.account == account { return old }
            return Place(account: account, hasWords: old.hasWords)
        }
    }

    private func work() async {
        defer { task = nil }
        while !Task.isCancelled {
            if !isVisible {
                guard places.contains(where: \.hasWords) else { return }
                try? await Task.sleep(for: .seconds(1.5))   // it may only have gone from one text field to the next
                if isVisible { continue }
                // Those that worked last time first: there may not be time for all.
                for place in places.sorted(by: { $0.failures < $1.failures }) where place.hasWords && !isVisible && !Task.isCancelled {
                    await round(place.account.slot)
                }
                for place in places where place.hasWords { remember(place.account) { $0.words = true } }
                if !isVisible { return }
            } else {
                for place in places where isVisible && !Task.isCancelled {
                    let now = CACurrentMediaTime()
                    if now >= place.nextLook || (place.hasWords && place.failures == 0 && now >= place.nextTelling && pause > 10) {
                        await round(place.account.slot)
                    }
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func change(_ slot: String, _ body: (inout Place) -> Void) {
        if let i = places.firstIndex(where: { $0.account.slot == slot }) { body(&places[i]) }
    }

    private func merge(_ news: Bool) async -> Bool {
        if !news, isExported { return true }
        isExported = true   // a word typed meanwhile takes it back
        let ok = await KeyboardEngine.shared.mergeWhenIdle()
        if !ok { isExported = false }
        return ok
    }

    private func round(_ slot: String) async {
        guard var place = places.first(where: { $0.account.slot == slot }) else { return }
        isBusy = true
        defer { isBusy = false }
        let account = place.account
        if place.drive == nil {
            place.drive = await Task.detached { account.open() }.value
            change(slot) { if $0.account == account { $0.drive = place.drive } }
        }
        guard let drive = place.drive, let words = places.first(where: { $0.account == account })?.hasWords else { return }
        change(slot) { $0.hasWords = false }
        do {
            let news = try await CloudRound(id: id, account: account, drive: drive, merge: { [weak self] in await self?.merge($0) ?? false }).run(words: words)
            let now = CACurrentMediaTime()
            change(slot) {
                $0.failures = 0
                $0.nextLook = now + (pause < 300 ? 30 : 300)
                if words { $0.nextTelling = now + 120 }
            }
            if news { for i in places.indices where places[i].account.slot != slot { places[i].hasWords = true } }
        } catch {
            change(slot) { $0.hasWords = $0.hasWords || words }
            guard !Task.isCancelled else { return }
            let code = CloudProblem.code(of: error), failures = place.failures + 1
            let wait: Double
            switch code {
            case "again": wait = 1
            case "engine", "damaged": wait = 20
            case "auth", "forbidden", "path", "quota", "api", "icloud", "insecure", "url", "tls": wait = 600
            default: wait = min(30 * pow(2, Double(failures - 1)), 600)
            }
            change(slot) {
                $0.failures = wait < 30 ? 0 : failures   // otherwise nothing to worry about
                $0.nextLook = CACurrentMediaTime() + wait
                $0.nextTelling = max($0.nextTelling, $0.nextLook)   // words that wait are no reason to hurry
            }
            if wait >= 30 { remember(account) { $0.problem = code } }
        }
    }

    private func remember(_ account: CloudAccount, _ change: (inout CloudMemory) -> Void) {
        let notes = CloudNotes(account)
        var memory = notes.load()
        change(&memory)
        notes.save(memory)
    }
}
