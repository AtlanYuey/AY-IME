import UIKit

/// Input view that lets `UIDevice.playInputClick()` work.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

final class KeyboardViewController: UIInputViewController {
    private var settings = AYSettings()
    private var root: KeyboardRootView?
    private let engine = KeyboardEngine()
    private let sync = KeyboardSync()
    private let feedback = KeyFeedback()
    private var heightConstraint: NSLayoutConstraint?

    private var chinese = true
    private var page: KeyboardPage = .letters
    private var shift: ShiftState = .off
    private var shiftIsAuto = false
    private var lastShiftTap: CFTimeInterval = 0
    private var lastSpaceTap: CFTimeInterval = 0
    private var layoutKind: AYSettings.Layout = .qwerty
    private var snapshot = RimeSnapshot()
    private var sideItems: [String] = []
    private var pendingKeys: [Int32] = []
    private var reloadWhenIdle = false
    private var hasAccess = false

    private var isT9: Bool { layoutKind == .t9 && chinese && page == .letters }
    private var schemaID: String { layoutKind == .t9 ? "wanxiang_t9" : "wanxiang" }
    private var isComposing: Bool { snapshot.isComposing }

    // MARK: lifecycle

    override func loadView() {
        let v = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        v.allowsSelfSizing = true
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        hasAccess = hasFullAccess && AppGroup.isAccessible
        if hasAccess {
            settings = AYSettings.load()
            FontRegistry.registerAll()
        }
        layoutKind = settings.input.defaultLayout

        let root = KeyboardRootView(style: makeStyle(), layout: KeyboardLayouts.make(layoutContext()))
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            root.topAnchor.constraint(equalTo: view.topAnchor),
            root.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.root = root
        wire(root)

        feedback.configure(settings.keyboard, fullAccess: hasFullAccess)
        engine.onStatusChange = { [weak self] in self?.engineStatusChanged() }
        sync.onChange = { [weak self] in self?.syncChanged() }
        sync.mergeDictionary = { [weak self] in
            guard let self else { return false }
            return await self.mergeDictionaryWhenIdle()
        }

        DarwinNotificationBridge.observe(.settingsChanged)
        DarwinNotificationBridge.observe(.deployed)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsDidChange),
                                               name: CrossProcessNotification.settingsChanged.name, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(dataDidDeploy),
                                               name: CrossProcessNotification.deployed.name, object: nil)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitVerticalSizeClass.self]) { (vc: Self, _) in
            vc.updateHeight()
            vc.refreshLayout()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateHeight()
        updateAutoShift()
        refreshLayout()
        if hasAccess {
            UserDefaults(suiteName: AppGroup.identifier)?.set(Date().timeIntervalSince1970, forKey: AppGroup.keyboardSeenKey)
        }
        if engine.isStale { engine.reload(hasAccess: hasAccess) }
        else { engine.start(schema: schemaID, hasAccess: hasAccess) }
        sync.keyboardAppeared(settings: settings, hasAccess: hasAccess)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isComposing {
            engine.clear()
            refreshSnapshot()
        }
        root?.setExpanded(false, animated: false)
        root?.setClipboardOpen(false, animated: false)
        sync.dismissSuggestion()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in self.updateHeight() })
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        updateAutoShift()
        refreshLayout()
    }

    // MARK: wiring

    private func wire(_ root: KeyboardRootView) {
        root.keys.onAction = { [weak self] action in self?.handle(action) }
        root.keys.onKeyDown = { [weak self] model in self?.feedback.keyDown(model) }
        root.keys.onCursorMove = { [weak self] offset in
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        }
        root.keys.onGlobe = { [weak self] view, event in
            guard let self, let event else { return }
            self.handleInputModeList(from: view, with: event)
        }
        root.keys.onSideListSelect = { [weak self] index in self?.sideListSelected(index) }
        root.bar.onSelect = { [weak self] index in self?.selectCandidate(index) }
        root.bar.onToolbar = { [weak self] item in
            guard let self else { return }
            switch item {
            case .toggleLayout: self.toggleLayout()
            case .dismiss: self.dismissKeyboard()
            case .clipboard: self.openClipboard()
            case .suggestion: self.pasteSuggestion()
            }
        }
        root.clipboard.onPick = { [weak self] text in
            guard let self else { return }
            self.insert(text)
            self.root?.setClipboardOpen(false, animated: true)
            self.updateAutoShift()
        }
        root.clipboard.onSend = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let message = await self.sync.sendPasteboard()
                self.root?.clipboard.flash(message)
            }
        }
        root.panel.onSelect = { [weak self] index in self?.selectCandidate(index) }
        root.panel.onBackspace = { [weak self] in self?.handle(.backspace) }
        root.panel.onReinput = { [weak self] in self?.handle(.reinput) }
    }

    // MARK: appearance

    private func makeStyle() -> KeyboardStyle {
        KeyboardStyle.make(settings: settings, traits: traitCollection,
                           keyboardAppearance: textDocumentProxy.keyboardAppearance)
    }

    private func layoutContext() -> LayoutContext {
        var c = LayoutContext()
        c.chinese = chinese
        c.page = page
        c.shift = shift
        c.t9 = layoutKind == .t9
        c.needsGlobe = needsInputModeSwitchKey
        if chinese && isComposing {
            c.returnTitle = "确认"
            c.returnAccented = false
        } else {
            let r = ReturnKeyTitle.title(for: textDocumentProxy.returnKeyType ?? .default, chinese: chinese)
            c.returnTitle = r.title
            c.returnAccented = r.accented
        }
        return c
    }

    private func refreshLayout() {
        guard let root else { return }
        root.update(style: makeStyle(), layout: KeyboardLayouts.make(layoutContext()),
                    showPinyin: settings.appearance.showPinyin)
        root.keys.calloutsEnabled = settings.keyboard.keyPopup
        root.keys.cursorDragEnabled = !isComposing
        root.bar.setToolbar(t9: layoutKind == .t9, message: bannerMessage(),
                            clipboard: sync.isPaired && settings.sync.clipboard,
                            suggestion: sync.suggestion?.text)
        refreshSideList()
    }

    private func refreshSideList() {
        guard let root, isT9 else { return }
        sideItems = isComposing ? T9Pinyin.choices(forInput: snapshot.input) : T9Pinyin.idlePunctuation
        root.keys.sideList.setItems(sideItems)
    }

    private func bannerMessage() -> String? {
        if !hasFullAccess { return "开启「完全访问」后可使用中文输入" }
        if engine.isSyncing { return nil }
        switch engine.status {
        case .noAccess: return "无法读取共享数据，请重新开启「完全访问」"
        case .notDeployed: return "请先打开「月影输入法」App 完成初始化"
        case .loading: return "正在加载词库…"
        case .failed: return "词库加载失败，请在 App 中重新部署"
        case .idle, .ready: return nil
        }
    }

    private func updateHeight() {
        guard let root else { return }
        let landscape = traitCollection.verticalSizeClass == .compact
        let h = root.preferredHeight(isLandscape: landscape)
        if let c = heightConstraint {
            c.constant = h
        } else {
            let c = view.heightAnchor.constraint(equalToConstant: h)
            c.priority = UILayoutPriority(999)
            c.isActive = true
            heightConstraint = c
        }
    }

    // MARK: notifications

    @objc private func settingsDidChange() {
        guard hasAccess else { return }
        settings = AYSettings.load()
        FontRegistry.registerAll()
        feedback.configure(settings.keyboard, fullAccess: hasFullAccess)
        refreshLayout()
    }

    @objc private func dataDidDeploy() {
        if isComposing { reloadWhenIdle = true } else { engine.reload(hasAccess: hasAccess) }
    }

    private func engineStatusChanged() {
        if engine.isReady, !pendingKeys.isEmpty {
            let keys = pendingKeys
            pendingKeys.removeAll()
            for k in keys { sendToRime(k) }
        }
        refreshLayout()
    }

    // MARK: sync

    private func syncChanged() {
        refreshLayout()
        if let root, root.isClipboardOpen {
            root.clipboard.update(computerName: sync.computerName, items: sync.items, state: sync.panelState)
        }
    }

    private func openClipboard() {
        guard let root else { return }
        sync.dismissSuggestion()
        root.clipboard.update(computerName: sync.computerName, items: sync.items, state: sync.panelState)
        root.setClipboardOpen(true, animated: true)
        sync.reloadClipboard()
    }

    private func pasteSuggestion() {
        guard let item = sync.suggestion else { return }
        if isComposing { commitHighlighted() }
        insert(item.text)
        sync.dismissSuggestion()
        updateAutoShift()
    }

    /// Waits for the current word to be finished, then lets librime merge the
    /// computer's dictionary snapshot.
    private func mergeDictionaryWhenIdle() async -> Bool {
        for _ in 0..<80 {
            if !isComposing && engine.isReady { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard !isComposing, engine.isReady else { return false }
        let ok = await engine.syncUserData()
        refreshSnapshot()
        return ok
    }

    // MARK: actions

    private func handle(_ action: KeyAction) {
        if sync.suggestion != nil { sync.dismissSuggestion() }
        switch action {
        case .character(let s): typeCharacter(s)
        case .t9Digit(let d):
            if let ch = d.first, let code = RimeKey.code(for: ch) { sendToRime(code) }
        case .t9Separator:
            if isComposing { sendToRime(0x27) }
        case .backspace:
            if isComposing { sendToRime(RimeKey.backSpace) } else { textDocumentProxy.deleteBackward() }
            updateAutoShift()
        case .space: typeSpace()
        case .returnKey: typeReturn()
        case .shift: tapShift()
        case .page(let p): switchPage(p)
        case .toggleLanguage: toggleLanguage()
        case .nextKeyboard: advanceToNextInputMode()
        case .reinput:
            if isComposing { engine.clear(); refreshSnapshot() }
        case .none: break
        }
    }

    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        textDocumentProxy.insertText(text)
    }

    private func typeCharacter(_ s: String) {
        if chinese, page == .letters, s.count == 1, let ch = s.first, ch.isASCII, ch.isLetter {
            if shift != .off && !isComposing {
                insert(s.uppercased())
                consumeShift()
                return
            }
            if let code = RimeKey.code(for: ch) {
                if engine.isReady { sendToRime(code); return }
                if engine.status == .loading { pendingKeys.append(code); return }
            }
            insert(s)          // Rime unavailable: still let the user type
            return
        }

        if chinese && isComposing { commitHighlighted() }
        var text = s
        if !chinese, page == .letters, shift != .off { text = s.uppercased() }
        insert(text)
        consumeShift()
        updateAutoShift()
    }

    private func typeSpace() {
        if chinese && isComposing {
            if settings.input.spaceSelectsFirst {
                sendToRime(RimeKey.space)
            } else {
                let raw = snapshot.input
                engine.clear()
                insert(raw)
                refreshSnapshot()
            }
            return
        }
        let now = CACurrentMediaTime()
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if !chinese, now - lastSpaceTap < 0.4, before.hasSuffix(" "),
           let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
            textDocumentProxy.deleteBackward()
            insert(". ")
            lastSpaceTap = 0
        } else {
            insert(" ")
            lastSpaceTap = now
        }
        if page != .letters, !chinese {
            page = .letters
            refreshLayout()
        }
        updateAutoShift()
    }

    private func typeReturn() {
        if isComposing {
            if isT9 {
                sendToRime(RimeKey.returnKey)
            } else {
                let raw = snapshot.input
                engine.clear()
                insert(raw)
                refreshSnapshot()
            }
            return
        }
        insert("\n")
        updateAutoShift()
    }

    private func tapShift() {
        let now = CACurrentMediaTime()
        switch shift {
        case .locked: shift = .off
        case .on: shift = (now - lastShiftTap < 0.35 && !shiftIsAuto) ? .locked : .off
        case .off: shift = .on
        }
        shiftIsAuto = false
        lastShiftTap = now
        refreshLayout()
    }

    private func consumeShift() {
        guard shift == .on else { return }
        shift = .off
        shiftIsAuto = false
        refreshLayout()
    }

    private func updateAutoShift() {
        guard !chinese, page == .letters, shift != .locked else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        var want = false
        switch textDocumentProxy.autocapitalizationType ?? .sentences {
        case .allCharacters:
            want = true
        case .words:
            want = before.isEmpty || before.last?.isWhitespace == true
        case .sentences:
            if before.isEmpty || before.last == "\n" {
                want = true
            } else if before.last == " " {
                let trimmed = before.trimmingCharacters(in: .whitespaces)
                want = trimmed.isEmpty || [".", "!", "?"].contains(trimmed.last)
            }
        default:
            want = false
        }
        if want && shift == .off {
            shift = .on
            shiftIsAuto = true
            refreshLayout()
        } else if !want && shift == .on && shiftIsAuto {
            shift = .off
            shiftIsAuto = false
            refreshLayout()
        }
    }

    private func switchPage(_ p: KeyboardPage) {
        if p != .letters && chinese && isComposing { commitHighlighted() }
        page = p
        if p == .letters { updateAutoShift() }
        refreshLayout()
    }

    private func toggleLanguage() {
        if isComposing {
            if isT9 {
                commitHighlighted()
            } else {
                let raw = snapshot.input
                engine.clear()
                insert(raw)
                refreshSnapshot()
            }
        }
        chinese.toggle()
        page = .letters
        shift = .off
        shiftIsAuto = false
        updateAutoShift()
        refreshLayout()
    }

    private func toggleLayout() {
        if isComposing {
            engine.clear()
            refreshSnapshot()
        }
        layoutKind = layoutKind == .t9 ? .qwerty : .t9
        engine.select(schema: schemaID)
        if hasAccess {
            settings.input.defaultLayout = layoutKind
            settings.save()
        }
        refreshLayout()
    }

    // MARK: Rime

    private func sendToRime(_ code: Int32, mask: Int32 = 0) {
        guard engine.isReady else {
            if engine.status == .loading { pendingKeys.append(code) }
            return
        }
        let handled = engine.process(code, mask: mask)
        if let commit = engine.takeCommit() { insert(commit) }
        if !handled {
            switch code {
            case RimeKey.returnKey: insert("\n")
            case RimeKey.backSpace: textDocumentProxy.deleteBackward()
            case 0x20..<0x7f:
                if let scalar = Unicode.Scalar(UInt32(code)) { insert(String(Character(scalar))) }
            default: break
            }
        }
        refreshSnapshot()
    }

    private func commitHighlighted() {
        guard isComposing, let first = snapshot.candidates.first(where: { $0.index == snapshot.highlighted })
                ?? snapshot.candidates.first else { return }
        selectCandidate(first.index)
    }

    private func selectCandidate(_ index: Int) {
        engine.selectCandidate(index)
        if let commit = engine.takeCommit() { insert(commit) }
        refreshSnapshot()
    }

    private func sideListSelected(_ index: Int) {
        guard index < sideItems.count else { return }
        let item = sideItems[index]
        if isComposing {
            if let input = T9Pinyin.apply(item, to: snapshot.input) {
                engine.setInput(input)
                refreshSnapshot()
            }
        } else {
            insert(item)
        }
    }

    private func refreshSnapshot() {
        let wasComposing = isComposing
        snapshot = engine.snapshot()
        root?.update(snapshot: snapshot)
        if wasComposing != isComposing {
            refreshLayout()
            if !isComposing, reloadWhenIdle {
                reloadWhenIdle = false
                engine.reload(hasAccess: hasAccess)
            }
        } else {
            refreshSideList()
        }
    }
}
