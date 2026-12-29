import QuartzCore
import UIKit

/// When the keyboard looks into the cloud storage: as soon as it appears and every half minute
/// while it is in use. New words go up in a pause and once more when the keyboard goes away.
@MainActor
final class KeyboardCloud {
    /// One for all keyboards of the process, like the engine.
    static let shared = KeyboardCloud()

    /// Seconds since the last key.
    private var pause: Double { KeyboardEngine.shared.user?.pause ?? .infinity }

    private var data = CloudData()
    private var drive: (any CloudDrive)?
    private var isVisible = false, isBusy = false
    /// Typed here and not told yet.
    private var hasWords = false
    private var task: Task<Void, Never>?
    private var nextLook = 0.0, nextTelling = 0.0, failures = 0

    private init() {
        DarwinNotificationBridge.observe(.cloudChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged), name: CrossProcessNotification.cloudChanged.name, object: nil)
    }

    func appeared(hasAccess: Bool) {
        isVisible = hasAccess
        guard hasAccess else { return }
        take(CloudStore.load())
        if failures == 0 { nextLook = 0 }
        if task == nil { task = Task { [weak self] in await self?.work() } }
    }

    func disappeared() {
        guard isVisible else { return }
        isVisible = false
        guard hasWords || isBusy, data.isActive, let task else { return }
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
    func changed() { hasWords = true }

    @objc private func accountChanged() {
        guard isVisible else { return }
        take(CloudStore.load())
    }

    private func take(_ new: CloudData) {
        guard new != data else { return }
        if new.account != data.account { drive = nil }   // it keeps the pass Google gives for an hour
        data = new
        (failures, nextLook) = (0, 0)
    }

    private func work() async {
        defer { task = nil }
        while !Task.isCancelled {
            let now = CACurrentMediaTime()
            if !isVisible {
                guard hasWords, data.isActive else { return }
                try? await Task.sleep(for: .seconds(1.5))   // it may only have gone from one text field to the next
                if isVisible { continue }
                await round()
                if hasWords { remember { $0.words = true } }
                if !isVisible { return }
            } else if data.isActive, now >= nextLook || (hasWords && failures == 0 && now >= nextTelling && pause > 10) {
                await round()
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func round() async {
        isBusy = true
        defer { isBusy = false }
        let account = data.account
        if drive == nil { drive = await Task.detached { account.open() }.value }
        guard let drive, account == data.account else { return }
        let words = hasWords
        hasWords = false
        do {
            try await CloudRound(data: data, drive: drive, merge: { await KeyboardEngine.shared.mergeWhenIdle() }).run(words: words)
            failures = 0
            let now = CACurrentMediaTime()
            nextLook = now + (pause < 300 ? 30 : 300)
            if words { nextTelling = now + 120 }
        } catch {
            hasWords = hasWords || words
            guard !Task.isCancelled else { return }
            let code = CloudProblem.code(of: error)
            failures += 1
            let wait: Double
            switch code {
            case "again": wait = 1
            case "engine", "damaged": wait = 20
            case "auth", "forbidden", "path", "quota", "api", "icloud", "insecure", "url", "tls": wait = 600
            default: wait = min(30 * pow(2, Double(failures - 1)), 600)
            }
            if wait < 30 { failures = 0 }   // nothing to worry about
            nextLook = CACurrentMediaTime() + wait
            if wait >= 30 { remember { $0.problem = code } }
        }
    }

    private func remember(_ change: (inout CloudMemory) -> Void) {
        var memory = CloudMemory.load()
        change(&memory)
        memory.save()
    }
}
