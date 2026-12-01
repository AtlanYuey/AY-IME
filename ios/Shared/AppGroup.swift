import Foundation

/// Locations shared between the app and the keyboard extension.
///
/// The keyboard can only reach the App Group container when the user has
/// granted it Full Access, so every caller must handle `isAccessible == false`.
enum AppGroup {
    static let identifier = "group.com.atlanyuey.ayime"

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
        for dir in [rimeUserDir, rimeSharedDir, fontsDir, logsDir, hotwordsStagingDir] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// Darwin notifications used to tell the other process that something changed.
enum CrossProcessNotification: String {
    case settingsChanged = "com.atlanyuey.ayime.settings-changed"
    case deployed = "com.atlanyuey.ayime.deployed"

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
    var hotwordsVersion: String = ""    // installed hot-word dictionary version
    var hotwordsCheckedAt: Double = 0
    var lastDeployError: String?

    static func load() -> EngineState {
        guard let data = try? Data(contentsOf: AppGroup.stateURL),
              let state = try? JSONDecoder().decode(EngineState.self, from: data) else { return EngineState() }
        return state
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: AppGroup.stateURL, options: .atomic)
        }
    }
}
