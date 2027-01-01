import UIKit

/// The group of devices as seen from the keyboard: what was copied anywhere, an offer for a text
/// copied elsewhere a moment ago, and the exchange of words.
@MainActor
final class KeyboardSync {
    /// Text copied on another device within the last few minutes.
    private(set) var suggestion: Clip?
    var onChange: (() -> Void)?
    /// Something for the user to read, once.
    var onNotice: ((String) -> Void)?

    private let node = SyncNode()
    private var settings = AYSettings.Sync()
    private var hasAccess = false
    private var isVisible = false
    private var watch: Task<Void, Never>?
    private var hasLooked = false

    /// Runs librime's merge once nothing is being composed. Provided by the controller.
    var mergeDictionary: (@MainActor () async -> Bool)? {
        get { node.mergeDictionary }
        set { node.mergeDictionary = newValue }
    }

    init() {
        node.onChange = { [weak self] in self?.changed() }
        DarwinNotificationBridge.observe(.clipsChanged)
        DarwinNotificationBridge.observe(.devicesChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(clipsChanged),
                                               name: CrossProcessNotification.clipsChanged.name, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged),
                                               name: CrossProcessNotification.devicesChanged.name, object: nil)
    }

    /// There are other devices, and copied texts go to them.
    var isSharing: Bool { hasAccess && settings.enabled && settings.clipboard && !SyncStore.load().group.isEmpty }
    /// Texts copied here go there by themselves.
    private var sendsCopies: Bool { isSharing && settings.sendCopies }

    // MARK: lifetime

    func keyboardAppeared(settings: AYSettings, hasAccess: Bool) {
        self.settings = settings.sync
        self.hasAccess = hasAccess
        isVisible = true
        hidden = nil
        guard hasAccess else {
            suggestion = nil
            return
        }
        node.start(settings.sync)
        changed()
    }

    /// The keyboard is on the screen. iOS 27 lets nobody read the clipboard before that.
    func keyboardStands() {
        guard isVisible, hasAccess else { return }
        watch?.cancel()
        hasLooked = false
        // Copied while the keyboard stands: the others have it a moment later.
        watch = Task { [weak self] in
            var wait = 400
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self else { return }
                self.look(exact: self.hasLooked)
                self.hasLooked = true
                wait = 1500
                if self.suggestion != nil { self.changed() }   // it is not offered for ever
            }
        }
    }

    func keyboardDisappeared() {
        isVisible = false
        watch?.cancel()
        watch = nil
        node.stop()
        suggestion = nil
        guard hasAccess, hasLooked else { return }
        let time = ClipStore.now
        ClipStore.update { $0.looked = time }
    }

    private var toldDenied = false
    private func look(exact: Bool) {
        guard hasAccess else { return }
        guard sendsCopies else { return ClipStore.glance() }
        ClipStore.look(share: true, exact: exact, again: true) { [weak self] look in
            guard let self, self.isVisible else { return }   // gone before the user answered
            switch look {
            case .copied:
                self.node.push(clips: true)
                self.changed()
            case .denied:
                guard !self.toldDenied else { return }
                self.toldDenied = true
                self.onNotice?("没有粘贴权限，复制的文字没有发到其他设备")
            case .nothing, .protected:
                break
            }
        }
    }

    // MARK: clipboard

    var clips: [Clip] { hasAccess ? ClipStore.load().items : [] }

    /// Where a text was copied, for the list. nil: here.
    func origin(of clip: Clip) -> String? {
        guard !clip.from.isEmpty else { return nil }
        let state = SyncStore.load()
        return clip.from == state.deviceID ? nil : state.group.label(clip.from) ?? "其他设备"
    }

    /// The user wants the clipboard in the list, and with the others if there are any.
    func readClipboard(_ then: @escaping @MainActor (ClipStore.Look) -> Void) {
        guard hasAccess else { return then(.nothing) }
        ClipStore.look(share: isSharing, exact: true) { [weak self] look in
            if look == .copied { self?.node.push(clips: true) }
            then(look)
        }
    }

    /// Copies with the keyboard. From a password field the text stays out of the list.
    func copy(_ text: String, isSecret: Bool) {
        guard hasAccess, !isSecret else {
            UIPasteboard.general.string = text
            if hasAccess { ClipStore.skip() }
            return
        }
        ClipStore.copy(text, share: sendsCopies)
        if sendsCopies { node.push(clips: true) }
    }

    func remove(_ clip: Clip) { ClipStore.update { $0.remove(clip.id) } }
    func clear() { ClipStore.update { $0.clear() } }

    /// One line on the connections, for the list. nil: there are no other devices.
    var summary: String? {
        guard isSharing else { return nil }
        let group = SyncStore.load().group, peers = group.peers, labels = group.labels
        let online = peers.compactMap { node.status[$0.id] == .online ? labels[$0.id] : nil }
        if !online.isEmpty {
            return "已连接 " + (online.count <= 2 ? online.joined(separator: "、") : "\(online.count) 台设备")
        }
        if peers.contains(where: { node.status[$0.id] == .connecting }) { return "正在连接其他设备…" }
        if peers.count == 1, case .offline(let why) = node.status[peers[0].id] { return "\(peers[0].member.shown)：\(why)" }
        return "其他设备都不在线"
    }

    func reconnect() { node.connect(again: true) }

    /// A setting was changed here, or by the app, or came from another device: whoever does not have
    /// it yet gets it.
    func setupChanged() {
        guard isVisible, hasAccess, settings.settings else { return }
        telling?.cancel()
        telling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.node.push(ai: true)
        }
    }
    private var telling: Task<Void, Never>?

    // MARK: offer

    /// The text of the offer. It goes on the clipboard, too: the user may want it again.
    func useSuggestion() -> String? {
        guard let clip = suggestion else { return nil }
        ClipStore.place(clip.text)
        dismissSuggestion()
        return clip.text
    }

    func dismissSuggestion() {
        guard suggestion != nil else { return }
        ClipStore.update { $0.endOffer() }
        suggestion = nil
        onChange?()
    }

    /// Typing goes on; the offer comes back with the next text or the next time.
    func hideSuggestion() {
        guard suggestion != nil else { return }
        hidden = suggestion?.id
        suggestion = nil
        onChange?()
    }
    private var hidden: String?

    private func changed() {
        guard isVisible else { return }
        let me = SyncStore.load().deviceID, time = ClipStore.now
        let next = isSharing ? ClipStore.update { $0.offer(me: me, now: time) } : nil
        if next?.id != hidden { hidden = nil }
        suggestion = hidden == nil ? next : nil
        onChange?()
    }

    @objc private func clipsChanged() { changed() }

    @objc private func devicesChanged() {
        node.connect()
        changed()
    }
}
