import Foundation

/// The settings as the other devices get them, and theirs put into settings.json. Which change
/// counts is decided by `SettingsLog`, kept in settings-log.json next to it.
enum SettingsSync {
    private static let lock = NSRecursiveLock()
    private static var url: URL { AppGroup.root.appendingPathComponent("settings-log.json") }

    private static func values(_ settings: AYSettings) -> [String: SettingValue] {
        guard let tree = tree(settings) else { return [:] }
        let kind = DeviceModel.kind
        var out: [String: SettingValue] = [:]
        for (path, value) in tree.leaves { if let key = SettingsLog.key(path, kind: kind) { out[key] = value } }
        return out
    }

    private static func tree(_ settings: AYSettings) -> SettingTree? {
        (try? JSONEncoder().encode(settings)).flatMap { try? JSONDecoder().decode(SettingTree.self, from: $0) }
    }

    private static func write(_ log: SettingsLog) {
        if let data = try? JSONEncoder().encode(log) {
            try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    /// Compares settings.json with what was known of it. What the app and the keyboard changed since
    /// then was changed when the file was written.
    @discardableResult
    static func note() -> SettingsLog {
        lock.lock()
        defer { lock.unlock() }
        var log = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SettingsLog.self, from: $0) } ?? SettingsLog()
        let before = log
        let written = (try? FileManager.default.attributesOfItem(atPath: AppGroup.settingsURL.path))?[.modificationDate] as? Date
        log.note(values(AYSettings.load()), defaults: values(AYSettings()), when: ((written?.timeIntervalSince1970 ?? 1) * 1000).rounded(.down))
        if log != before { write(log) }
        return log
    }

    /// For the other devices.
    static var shared: SharedSettings { note().shared }

    /// From another device. The app and the keyboard hear of it like of any change.
    static func merge(_ remote: SharedSettings?) {
        guard let remote, !remote.entries.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var log = note()
        guard log.merge(remote, now: SyncClient.nowMs) else { return }
        write(log)   // first: these are not changes of this device
        let now = AYSettings.load(), due = log.due(values(now))
        guard !due.isEmpty, var tree = tree(now) else { return }
        for (key, value) in due {
            if let path = SettingsLog.path(key, kind: DeviceModel.kind) { tree.set(path.split(separator: "."), value) }
        }
        guard let next = (try? JSONEncoder().encode(tree)).flatMap({ try? JSONDecoder().decode(AYSettings.self, from: $0) })?.sanitized() else { return }
        if next != now { next.save() }
        log.written(due.keys, now: values(next))
        write(log)
    }
}
