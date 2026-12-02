import UIKit

/// LAN sync as seen from the keyboard: the computer's clipboard, a paste
/// suggestion for text copied a moment ago, and the periodic dictionary merge.
@MainActor
final class KeyboardSync {
    private(set) var isPaired = false
    private(set) var computerName = ""
    private(set) var items: [ClipItem] = []
    private(set) var panelState: ClipboardPanel.State = .loading
    /// Text copied on the computer within the last few minutes and not offered yet.
    private(set) var suggestion: ClipItem?

    var onChange: (() -> Void)?
    /// Runs librime's merge once nothing is being composed. Provided by the controller.
    var mergeDictionary: (@MainActor () async -> Bool)?

    private var task: Task<Void, Never>?
    private var lastRefresh: Double = 0
    private var lastDictAttempt: Double = 0
    private var settings = AYSettings.Sync()

    private static let suggestionWindow: Double = 3 * 60
    private static let dictionaryInterval: Double = 30 * 60
    private static let retryInterval: Double = 5 * 60
    private var now: Double { Date().timeIntervalSince1970 }

    /// Called whenever the keyboard appears.
    func keyboardAppeared(settings: AYSettings, hasAccess: Bool) {
        self.settings = settings.sync
        let state = SyncStore.load()
        let paired = hasAccess && settings.sync.enabled && state.computer != nil
        if paired != isPaired || computerName != (state.computer?.name ?? "") {
            isPaired = paired
            computerName = state.computer?.name ?? ""
            if !paired {
                items = []
                suggestion = nil
            }
            onChange?()
        }
        guard paired, task == nil, now - lastRefresh > 4 else { return }
        task = Task { [weak self] in
            await self?.refresh()
            self?.task = nil
        }
    }

    /// The user acted on (or ignored) the suggestion; do not offer it again.
    func dismissSuggestion() {
        guard suggestion != nil else { return }
        suggestion = nil
        onChange?()
    }

    func reloadClipboard() {
        guard isPaired, task == nil else { return }
        lastRefresh = 0
        task = Task { [weak self] in
            await self?.refresh(dictionary: false)
            self?.task = nil
        }
    }

    /// Sends this device's clipboard to the computer; returns a short status for the user.
    func sendPasteboard() async -> String {
        guard UIPasteboard.general.hasStrings, let text = UIPasteboard.general.string, !text.isEmpty else {
            return "剪贴板里没有文字"
        }
        do {
            try await SyncClient.sendClipboard(text)
            return "已发送到「\(computerName)」"
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: refresh

    private func refresh(dictionary: Bool = true) async {
        lastRefresh = now
        let state = SyncStore.load()
        let wantsClipboard = settings.clipboard
        let wantsDictionary = dictionary && settings.dictionary
            && (state.dictSyncRequested
                || (now - state.lastDictSync > Self.dictionaryInterval && now - lastDictAttempt > Self.retryInterval))
        guard wantsClipboard || wantsDictionary else { return }
        if wantsClipboard {
            panelState = .loading
            onChange?()
        }

        let conn: SyncConnection
        do {
            conn = try await SyncClient.connect()
        } catch {
            if wantsClipboard {
                panelState = .message(error.localizedDescription)
                onChange?()
            }
            return
        }
        defer { conn.close() }

        do {
            let info = try await SyncClient.ping(on: conn)
            if wantsClipboard {
                if info.clipboard == false {
                    items = []
                    panelState = .message("电脑上关闭了剪贴板同步")
                } else {
                    let result = try await SyncClient.clipboard(after: 0, on: conn)
                    receive(result.items, latest: result.seq, state: state)
                    panelState = .ready
                }
                onChange?()
            }
            if wantsDictionary, info.dictionary != false {
                await syncDictionary(on: conn)
            }
        } catch {
            if wantsClipboard {
                panelState = .message(error.localizedDescription)
                onChange?()
            }
        }
    }

    private func receive(_ all: [ClipItem], latest: Double, state: SyncState) {
        items = all.filter { $0.from != state.deviceID }
        // The computer numbers its clipboard from 1 after each restart.
        let seen = latest < state.lastClipSeq ? 0 : state.lastClipSeq
        if let newest = items.first, newest.seq > seen, now - newest.time < Self.suggestionWindow {
            suggestion = newest
        }
        SyncStore.update { $0.lastClipSeq = latest }
    }

    private func syncDictionary(on conn: SyncConnection) async {
        lastDictAttempt = now
        do {
            // 1. The computer merges what we sent last time and exports its own snapshot.
            let response = try await conn.request(SyncRequest(op: "dict.get"), timeout: 100)
            guard let installation = response.installation else { throw SyncError.protocolError }
            try RimeSyncFiles.store(response.files ?? [], installation: installation)
            // 2. Merge it here; librime also exports our own snapshot.
            guard let merge = mergeDictionary, await merge() else { throw SyncError.server("merge") }
            // 3. Send ours back.
            guard let mine = RimeSyncFiles.installationID() else { throw SyncError.server("engine") }
            let files = RimeSyncFiles.ownSnapshots()
            if !files.isEmpty {
                _ = try await conn.request(SyncRequest(op: "dict.put", installation: mine, files: files), timeout: 60)
            }
            let time = now
            SyncStore.update {
                $0.lastDictSync = time
                $0.lastDictError = nil
                $0.dictSyncRequested = false
            }
        } catch {
            let message = error.localizedDescription
            SyncStore.update { $0.lastDictError = message }
        }
    }
}
