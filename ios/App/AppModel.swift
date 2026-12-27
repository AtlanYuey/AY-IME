import BackgroundTasks
import Observation
import UIKit

/// App-wide state: settings, deployment and hot-word status.
@Observable
@MainActor
final class AppModel {
    enum DeployState: Equatable {
        case idle, deploying, failed(String)
    }

    enum PairingPhase: Equatable {
        case ready, working, done, needsPermission, failed(String)
    }

    enum SyncConnection: Equatable {
        case unknown, checking, online, offline(String)
    }

    nonisolated static let hotwordsTaskID = "com.atlanyuey.ayime.hotwords"

    var settings: AYSettings {
        didSet { if settings != oldValue { settingsDidChange(from: oldValue) } }
    }
    private(set) var deployState: DeployState = .idle
    private(set) var engineState = EngineState.load()
    private(set) var importedFonts: [FontRegistry.ImportedFont] = []
    private(set) var isUpdatingHotwords = false
    private(set) var hotwordMessage: String?
    private(set) var keyboardSeen = false
    private(set) var keyboardAdded = false

    let ai = AiModel()
    private(set) var syncState = SyncStore.load()
    private(set) var syncConnection: SyncConnection = .unknown
    private(set) var pairingPhase: PairingPhase = .ready
    private(set) var clipboardMessage: String?
    /// Set when a pairing QR code opened the app; drives the confirmation sheet.
    var pendingPairing: PairingLink?

    private var deployTask: Task<Void, Never>?
    private var deployAgain = false
    private var deployBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var suppressSettingsSave = false

    init() {
        AppGroup.ensureDirectories()
        settings = AYSettings.load()
        FontRegistry.registerAll()
        importedFonts = FontRegistry.importedFonts()
        refreshKeyboardStatus()
    }

    // MARK: lifecycle

    func onLaunch() async {
        if needsDeploy { await deploy() }
        await updateHotwordsIfDue()
    }

    func onBecameActive() {
        let latest = AYSettings.load()
        if latest != settings {
            suppressSettingsSave = true
            settings = latest
            suppressSettingsSave = false
        }
        FontRegistry.registerAll()
        importedFonts = FontRegistry.importedFonts()
        engineState = EngineState.load()
        syncState = SyncStore.load()
        ai.reload()
        Task { await ai.sync() }
        refreshKeyboardStatus()
        if needsDeploy, deployState != .deploying {
            Task { await deploy() }
        }
    }

    func refreshKeyboardStatus() {
        let seen = UserDefaults(suiteName: AppGroup.identifier)?.double(forKey: AppGroup.keyboardSeenKey) ?? 0
        keyboardSeen = seen > 0
        let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards") ?? []
        let extensionID = (Bundle.main.bundleIdentifier ?? "com.atlanyuey.ayime") + ".keyboard"
        keyboardAdded = keyboards.contains { $0 == extensionID || $0.hasPrefix(extensionID + ".") }
    }

    var needsDeploy: Bool {
        engineState.deployStamp == 0
            || engineState.dataVersion != DataInstaller.bundledVersion
            || engineState.deployedConfigHash != RimeConfigWriter.render(settings).hash
    }

    // MARK: settings

    private func settingsDidChange(from old: AYSettings) {
        guard !suppressSettingsSave else { return }
        settings.save()
        if old.sync.enabled, old.sync.ai, !(settings.sync.enabled && settings.sync.ai) { ai.forgetAccount() }
        if !(old.sync.enabled && old.sync.ai), settings.sync.enabled, settings.sync.ai { Task { await ai.sync() } }
        if RimeConfigWriter.render(settings).hash != RimeConfigWriter.render(old).hash {
            scheduleDeploy()
        }
    }

    private func scheduleDeploy() {
        deployTask?.cancel()
        deployTask = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await deploy()
        }
    }

    // MARK: deployment

    private func endDeployBackgroundTask() {
        guard deployBackgroundTask != .invalid else { return }
        let id = deployBackgroundTask
        deployBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    func deploy(force: Bool = false) async {
        guard deployState != .deploying else {
            deployAgain = true
            return
        }
        deployState = .deploying
        let snapshot = settings
        let app = UIApplication.shared
        endDeployBackgroundTask()
        deployBackgroundTask = app.beginBackgroundTask(withName: "deploy") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endDeployBackgroundTask()
            }
        }
        let outcome = await Task.detached(priority: .userInitiated) {
            Deployer.run(settings: snapshot, force: force)
        }.value
        endDeployBackgroundTask()
        engineState = EngineState.load()
        deployState = outcome.ok ? .idle : .failed(outcome.message ?? "词库没有编译成功")
        if deployAgain {
            deployAgain = false
            await deploy()
        }
    }

    // MARK: hot words

    var hotwordsDue: Bool {
        Date().timeIntervalSince1970 - engineState.hotwordsCheckedAt > 2 * 3600
    }

    func updateHotwordsIfDue() async {
        guard settings.hotwords.autoUpdate, hotwordsDue else { return }
        await updateHotwords(userInitiated: false)
    }

    func updateHotwords(userInitiated: Bool) async {
        guard !isUpdatingHotwords else { return }
        isUpdatingHotwords = true
        defer { isUpdatingHotwords = false }
        do {
            switch try await HotwordUpdater.update() {
            case .upToDate(let version):
                hotwordMessage = userInitiated ? "已是最新（\(version)）" : nil
            case .updated(let version, let count):
                hotwordMessage = "已更新到 \(version)，共 \(count) 个热词"
                await deploy()
            }
        } catch {
            if userInitiated { hotwordMessage = error.localizedDescription }
        }
        engineState = EngineState.load()
    }

    /// Background refresh without UI: download new hot words and redeploy.
    nonisolated static func backgroundRefresh() async {
        let settings = AYSettings.load()
        let state = EngineState.load()
        guard settings.hotwords.autoUpdate,
              Date().timeIntervalSince1970 - state.hotwordsCheckedAt > 2 * 3600 else { return }
        guard case .updated = try? await HotwordUpdater.update() else { return }
        _ = await Task.detached(priority: .utility) {
            Deployer.run(settings: settings, force: false)
        }.value
    }

    nonisolated static func scheduleHotwordRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: hotwordsTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: sync

    func handleOpenURL(_ url: URL) {
        guard pairingPhase != .working, let link = PairingLink(url: url) else { return }
        pairingPhase = .ready
        pendingPairing = link
    }

    func reloadSyncState() {
        syncState = SyncStore.load()
    }

    func pair(_ link: PairingLink) async {
        guard pairingPhase != .working else { return }
        pairingPhase = .working
        if await LocalNetworkProbe.check() == .denied {
            pairingPhase = .needsPermission
            return
        }
        var failure: Error?
        for attempt in 0..<2 {
            do {
                _ = try await SyncClient.pair(link, deviceName: UIDevice.current.model)
                if !settings.sync.enabled { settings.sync.enabled = true }
                syncState = SyncStore.load()
                syncConnection = .online
                pairingPhase = .done
                Task { await ai.sync() }
                return
            } catch {
                failure = error
                // The first attempt can race the Local Network prompt.
                guard attempt == 0, (error as? SyncError) == .unreachable else { break }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
        pairingPhase = .failed(failure?.localizedDescription ?? "配对失败")
    }

    func checkSyncConnection() async {
        guard syncState.computer != nil, syncConnection != .checking else { return }
        syncConnection = .checking
        do {
            _ = try await SyncClient.ping()
            syncConnection = .online
        } catch {
            syncConnection = .offline(error.localizedDescription)
        }
        syncState = SyncStore.load()
    }

    func sendClipboard(_ text: String) async {
        let text = text.trimmingCharacters(in: .newlines)
        guard !text.isEmpty else {
            clipboardMessage = "剪贴板里没有文字"
            return
        }
        guard text.utf8.count <= SyncStore.maxClipboardBytes else {
            clipboardMessage = "剪贴板文字过大（超过 1 MB）"
            return
        }
        clipboardMessage = "正在发送…"
        do {
            try await SyncClient.sendClipboard(text)
            clipboardMessage = "已发送到「\(syncState.computer?.name ?? "电脑")」"
            syncConnection = .online
        } catch {
            clipboardMessage = error.localizedDescription
        }
    }

    func requestDictionarySync() {
        SyncStore.update { $0.dictSyncRequested = true }
        syncState = SyncStore.load()
    }

    func forgetComputer() {
        SyncStore.forget()
        ai.forgetAccount()
        syncState = SyncStore.load()
        syncConnection = .unknown
        clipboardMessage = nil
    }

    // MARK: fonts

    func importFont(from url: URL) throws -> [String] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let families = try FontRegistry.importFont(from: url)
        importedFonts = FontRegistry.importedFonts()
        return families
    }

    func removeFont(_ font: FontRegistry.ImportedFont) {
        if font.families.contains(settings.appearance.fontFamily) {
            settings.appearance.fontFamily = "system"
        }
        FontRegistry.remove(font)
        importedFonts = FontRegistry.importedFonts()
    }
}
