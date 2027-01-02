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

    nonisolated static let hotwordsTaskID = "com.atlanyuey.ayime.hotwords"
    nonisolated static let wordsTaskID = "com.atlanyuey.ayime.words"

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
    /// How the other devices can be reached right now.
    private(set) var deviceStatus: [String: SyncNode.Status] = [:]
    private(set) var pairingPhase: PairingPhase = .ready
    /// The QR code that another phone scans; nil while none is shown.
    private(set) var ownCode: URL?
    private(set) var ownCodeEnds: Date?
    /// Names of the devices that came in with it.
    private(set) var joined: [String] = []
    private(set) var clipboardMessage: String?
    /// Set when a pairing QR code opened the app; drives the confirmation sheet.
    var pendingPairing: PairingLink?

    let cloud = CloudModel()

    private let node = SyncNode()
    private var isActive = false
    private var showsCode = false
    private var deployTask: Task<Void, Never>?
    private var deployAgain = false
    private var tellTask: Task<Void, Never>?
    private var deployBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var suppressSettingsSave = false

    init() {
        AppGroup.ensureDirectories()
        settings = AYSettings.load()
        FontRegistry.registerAll()
        importedFonts = FontRegistry.importedFonts()
        refreshKeyboardStatus()
        node.onChange = { [weak self] in self?.nodeChanged() }
        ai.onChange = { [weak self] in
            self?.node.push(ai: true)
            self?.cloud.syncConfig()
        }
        cloud.onChange = { [weak self] in self?.node.push(ai: true) }
        for change in [CrossProcessNotification.devicesChanged, .aiChanged, .cloudChanged] {
            DarwinNotificationBridge.observe(change)
            NotificationCenter.default.addObserver(forName: change.name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sharedStateChanged() }
            }
        }
        DarwinNotificationBridge.observe(.settingsChanged)
        NotificationCenter.default.addObserver(forName: CrossProcessNotification.settingsChanged.name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadSettings() }
        }
    }

    /// The keyboard or another device changed something.
    private func reloadSettings() {
        let latest = AYSettings.load()
        guard latest != settings else { return }
        suppressSettingsSave = true
        settings = latest
        suppressSettingsSave = false
        if isActive, needsDeploy { scheduleDeploy() }
    }

    /// What was changed here goes to the other devices, a moment after the last touch.
    private func tellOthers() {
        tellTask?.cancel()
        tellTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            node.push(ai: true)
            cloud.syncConfig()
        }
    }

    // MARK: lifecycle

    func onLaunch() async {
        if needsDeploy { await deploy() }
        await updateHotwordsIfDue()
    }

    func onBecameActive() {
        reloadSettings()
        FontRegistry.registerAll()
        importedFonts = FontRegistry.importedFonts()
        engineState = EngineState.load()
        isActive = true
        ai.reload()
        node.start(settings.sync)
        nodeChanged()
        cloud.carry()
        cloud.syncConfig()
        refreshKeyboardStatus()
        if needsDeploy, deployState != .deploying {
            Task { await deploy() }
        }
    }

    /// iOS lets no app hold connections in the background.
    func onResignedActive() {
        isActive = false
        node.stop()
        nodeChanged()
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
            || engineState.deployedWords != engineState.wordsVersion
    }

    // MARK: settings

    private func settingsDidChange(from old: AYSettings) {
        guard !suppressSettingsSave else { return }
        settings.save()
        if settings.sync != old.sync {
            if !(settings.sync.enabled && settings.sync.ai) { ai.forgetAccount() }
            if isActive { node.start(settings.sync) }
            nodeChanged()
        }
        tellOthers()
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
                hotwordMessage = "已更新到 \(version)，共 \(count) 个词"
                await deploy()
            }
        } catch {
            if userInitiated { hotwordMessage = error.localizedDescription }
        }
        engineState = EngineState.load()
    }

    /// Background refresh without UI: download new hot words and redeploy.
    nonisolated static func backgroundRefresh() async {
        try? await ICloudMirror.sync()
        await CloudConfigRound.all()
        let settings = AYSettings.load()
        let state = EngineState.load()
        // Fuzzy sounds switched on on another device need the dictionaries built again.
        // So do words that were downloaded when iOS ended the app before they were compiled.
        var isNew = state.deployStamp > 0 &&
            (state.deployedConfigHash != RimeConfigWriter.render(settings).hash || state.deployedWords != state.wordsVersion)
        if settings.hotwords.autoUpdate, Date().timeIntervalSince1970 - state.hotwordsCheckedAt > 2 * 3600,
           case .updated = try? await HotwordUpdater.update() { isNew = true }
        guard isNew else { return }
        _ = await Task.detached(priority: .utility) {
            Deployer.run(settings: settings, force: false)
        }.value
    }

    /// SwiftUI's `backgroundTask` knows the short refresh only.
    nonisolated static func registerWordsTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: wordsTaskID, using: nil) { task in
            nonisolated(unsafe) let task = task   // finished once: here or when the time is up
            scheduleHotwordRefresh()
            let work = Task {
                await backgroundRefresh()
                if !Task.isCancelled { task.setTaskCompleted(success: true) }
            }
            task.expirationHandler = {
                work.cancel()
                task.setTaskCompleted(success: false)
            }
        }
    }

    nonisolated static func scheduleHotwordRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: hotwordsTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        try? BGTaskScheduler.shared.submit(request)
        // The refresh has half a minute, too little to compile the whole dictionary when 万象 has changed.
        // This one has minutes, when the device is not in use.
        let long = BGProcessingTaskRequest(identifier: wordsTaskID)
        long.requiresNetworkConnectivity = true
        long.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(long)
    }

    // MARK: sync

    /// ayime://pair… from the QR code of another device; from the keyboard ayime://paste, and
    /// ayime://settings, which only opens the app.
    func handleOpenURL(_ url: URL) {
        if url.host() == PasteAccess.page {
            PasteAccess.openSettings()
            return
        }
        guard pairingPhase != .working, let link = PairingLink(url: url) else { return }
        pairingPhase = .ready
        pendingPairing = link
    }

    private func nodeChanged() {
        syncState = SyncStore.load()
        deviceStatus = node.status
        ai.reload()
        cloud.reload()
        guard showsCode else { return }
        joined = node.joined.map { syncState.group.label($0) ?? "另一台设备" }
        ownCode = node.offerPairing()
        ownCodeEnds = node.offerEnds
    }

    private func sharedStateChanged() {
        if isActive { node.connect() }
        nodeChanged()
    }

    func pair(_ link: PairingLink) async {
        guard pairingPhase != .working else { return }
        pairingPhase = .working
        do {
            _ = try await SyncClient.pair(link)
            if !settings.sync.enabled { settings.sync.enabled = true }
            pairingPhase = .done
            node.connect()
            node.push(members: true)
            nodeChanged()
        } catch SyncError.permission {
            pairingPhase = .needsPermission
        } catch SyncError.unreachable {
            let denied = await LocalNetworkProbe.check() == .denied
            pairingPhase = denied ? .needsPermission : .failed(LocalNetwork.advice(computer: link.addresses))
        } catch {
            pairingPhase = .failed(error.localizedDescription)
        }
    }

    /// Shows a QR code for other phones and tablets, as long as the sheet is open: a new one for each,
    /// and when its time is over.
    func showCode() {
        if !settings.sync.enabled { settings.sync.enabled = true }
        showsCode = true
        node.endPairing()
        nodeChanged()
    }

    func renewCode() { nodeChanged() }

    func hideCode() {
        showsCode = false
        node.endPairing()
        (ownCode, ownCodeEnds, joined) = (nil, nil, [])
    }

    func reconnect() {
        node.connect(again: true)
        nodeChanged()
    }

    /// From the paste button: the text goes to all devices.
    func sendClipboard(_ text: String) {
        guard !text.isEmpty else {
            clipboardMessage = "剪贴板里没有文字"
            return
        }
        guard text.utf8.count <= ClipLog.maxBytes else {
            clipboardMessage = "文字太长（超过 256 KB）"
            return
        }
        ClipStore.record(text, share: true)
        node.push(clips: true)
        let names = syncState.group.peers.filter { deviceStatus[$0.id] == .online }.compactMap { syncState.group.label($0.id) }
        clipboardMessage = names.isEmpty ? "现在没有设备在线，连上后会自动送到" : "已发送到\(names.joined(separator: "、"))"
    }

    /// The other devices have the AI settings when this returns, as far as they can be reached.
    func shareAi() async {
        for task in node.push(ai: true) { await task.value }
    }

    func requestDictionarySync() {
        SyncStore.update { $0.dictSyncRequested = true }
        syncState = SyncStore.load()
    }

    /// Any device, this one too; all of them take the name over.
    func rename(_ id: String, _ name: String) {
        SyncStore.rename(id, name)
        nodeChanged()
        node.push(members: true)
    }

    /// Out of the group, on every device.
    func remove(_ peer: Peer) {
        let time = SyncClient.nowMs
        SyncStore.update { $0.group.remove(peer.id, now: time) }
        let account = SyncStore.load().group.peers.contains(where: \.account)
        AiStore.update { $0.account = account }
        node.connect()
        node.push(members: true)
        nodeChanged()
    }

    private(set) var isLeaving = false
    func leaveGroup() async {
        guard !isLeaving else { return }
        isLeaving = true
        node.stop()
        let me = SyncStore.load().deviceID
        await SyncClient.leaveGroup()
        ClipStore.update { $0.leaveGroup(me: me) }
        isLeaving = false
        clipboardMessage = nil
        if isActive { node.start(settings.sync) }
        nodeChanged()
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
