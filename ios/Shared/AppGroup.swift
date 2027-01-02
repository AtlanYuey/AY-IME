import Foundation

/// Locations shared between the app and the keyboard extension.
///
/// The keyboard can only reach the App Group container when the user has
/// granted it Full Access, so every caller must handle `isAccessible == false`.
enum AppGroup {
    static let identifier = "group.com.atlanyuey.ayime"
    /// Shared defaults key the keyboard sets when it runs with Full Access.
    static let keyboardSeenKey = "keyboardLastSeen"
    /// … and how long the small model took to answer, in milliseconds.
    static let senseTimeKey = "senseTime"

    static let containerURL: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: identifier)

    static var root: URL {
        containerURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AYIME", isDirectory: true)
    }

    /// Rime user directory: custom patches, user dictionaries, compiled build/.
    static var rimeUserDir: URL { root.appendingPathComponent("Rime", isDirectory: true) }
    /// Rime shared directory: scheme data copied from the app bundle.
    static var rimeSharedDir: URL { root.appendingPathComponent("RimeShared", isDirectory: true) }
    static var fontsDir: URL { root.appendingPathComponent("Fonts", isDirectory: true) }
    static var logsDir: URL { root.appendingPathComponent("Logs", isDirectory: true) }
    static var settingsURL: URL { root.appendingPathComponent("settings.json") }
    static var stateURL: URL { root.appendingPathComponent("state.json") }
    /// Which word the user typed after which (`WordHistory`); stays on this device.
    static var nextWordsURL: URL { root.appendingPathComponent("next-words.json") }
    /// What this device knows of the words in cloud storage (`CloudMemory`).
    static var cloudDir: URL { root.appendingPathComponent("Cloud", isDirectory: true) }
    static var hotwordsStagingDir: URL { root.appendingPathComponent("HotwordsStaging", isDirectory: true) }

    /// True when the container can actually be read and written.
    static var isAccessible: Bool {
        guard let url = containerURL else { return false }
        let probe = url.appendingPathComponent(".probe")
        do {
            try Data("ok".utf8).write(to: probe, options: .atomic)
            try? FileManager.default.removeItem(at: probe)
            return true
        } catch {
            return false
        }
    }

    static func ensureDirectories() {
        for dir in [rimeUserDir, rimeSharedDir, fontsDir, logsDir, cloudDir, hotwordsStagingDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Keeps librime's glog folder bounded so old logs do not accumulate on device.
    static func pruneLogs(maxFiles: Int = 20, maxTotalBytes: Int = 5 * 1024 * 1024) {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let urls = try? fm.contentsOfDirectory(at: logsDir, includingPropertiesForKeys: keys) else { return }
        let entries: [(url: URL, date: Date, size: Int)] = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }.sorted { $0.date > $1.date }
        var total = 0
        for (index, entry) in entries.enumerated() {
            total += entry.size
            if index >= maxFiles || total > maxTotalBytes {
                try? fm.removeItem(at: entry.url)
            }
        }
    }

    /// Numeric dot-separated version comparison (e.g. "2026.10.1" > "2026.9.1").
    static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        if a == b { return .orderedSame }
        let pa = a.split(separator: ".")
        let pb = b.split(separator: ".")
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let sa = i < pa.count ? pa[i] : "0"
            let sb = i < pb.count ? pb[i] : "0"
            if let na = Int(sa), let nb = Int(sb) {
                if na != nb { return na < nb ? .orderedAscending : .orderedDescending }
            } else if sa != sb {
                return sa < sb ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}

/// Darwin notifications used to tell the other process that something changed.
enum CrossProcessNotification: String, Hashable, Sendable {
    case settingsChanged = "com.atlanyuey.ayime.settings-changed"
    case deployed = "com.atlanyuey.ayime.deployed"
    case aiChanged = "com.atlanyuey.ayime.ai-changed"
    case devicesChanged = "com.atlanyuey.ayime.devices-changed"
    case clipsChanged = "com.atlanyuey.ayime.clips-changed"
    case cloudChanged = "com.atlanyuey.ayime.cloud-changed"

    func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(rawValue as CFString), nil, nil, true)
    }
}

/// Small persistent state shared by both processes (deployment bookkeeping).
struct EngineState: Codable, Equatable, Sendable {
    var dataVersion: String = ""        // version of the bundled scheme data that was copied
    var deployedConfigHash: String = "" // hash of the generated config at last deploy
    var deployStamp: Double = 0         // time of last successful deploy
    var hotwordsCheckedAt: Double = 0
    var lastDeployError: String?
    private var build: String?          // folder with the compiled data in use; nil: "build"
    private var words: String?          // optional: states written up to b20 do not have it
    /// The words that the compiled data has: others than `wordsVersion` if iOS ended the app in between.
    var deployedWords: String?

    /// Version of the installed hot words and words of topics.
    var wordsVersion: String {
        get { words ?? "" }
        set { words = newValue }
    }

    var buildDir: URL { AppGroup.rimeUserDir.appendingPathComponent(build ?? "build", isDirectory: true) }

    /// The folder that is not in use: the app compiles there while the keyboard types on.
    var otherBuildDir: URL {
        AppGroup.rimeUserDir.appendingPathComponent(build == "build-b" ? "build" : "build-b", isDirectory: true)
    }

    mutating func use(_ dir: URL) { build = dir.lastPathComponent }

    static func load() -> EngineState {
        guard let data = try? Data(contentsOf: AppGroup.stateURL),
              let state = try? JSONDecoder().decode(EngineState.self, from: data) else { return EngineState() }
        return state
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: AppGroup.stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

extension CrossProcessNotification {
    /// Name used when the Darwin notification is re-posted on `NotificationCenter.default`.
    var name: Notification.Name { Notification.Name(rawValue) }
}

/// Forwards Darwin notifications from the other process to `NotificationCenter.default`
/// on the main queue, so observers can use ordinary selector-based observation.
enum DarwinNotificationBridge {
    private final class Token: Sendable {
        static let shared = Token()
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var observed = Set<CrossProcessNotification>()

    static func observe(_ notification: CrossProcessNotification) {
        lock.lock()
        let inserted = observed.insert(notification).inserted
        lock.unlock()
        guard inserted else { return }
        let observer = Unmanaged.passUnretained(Token.shared).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), observer,
            { _, _, name, _, _ in
                guard let cfName = name?.rawValue else { return }
                let raw = cfName as String
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Notification.Name(raw), object: nil)
                }
            },
            notification.rawValue as CFString, nil, .deliverImmediately)
    }
}
