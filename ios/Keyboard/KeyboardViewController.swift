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
    private let translator = KeyboardTranslator()
    private let feedback = KeyFeedback()
    private var heightConstraint: NSLayoutConstraint?

    private var chinese = true
    private var preferredChinese = true
    private var lastKeyboardType: UIKeyboardType?
    private var lastSecure = false
    private var page: KeyboardPage = .letters
    private var symbolsReturn: KeyboardPage = .numbers
    private var shift: ShiftState = .off
    private var shiftIsAuto = false
    private var lastShiftTap: CFTimeInterval = 0
    private var lastSpaceTap: CFTimeInterval = 0
    private var lastSelfEditTime: CFTimeInterval = 0
    private var lastKeyTime: CFTimeInterval = 0
    private var layoutKind: AYSettings.Layout = .qwerty
    private var snapshot = RimeSnapshot()
    private var sideItems: [String] = []
    private var pendingKeys: [Int32] = []
    private var reloadWhenIdle = false
    private var hasAccess = false
    /// Text removed by the last swipe-up on delete, for swipe-down to restore.
    private var clearedText = ""
    private var clearedDraft = false
    /// Characters deleted by the delete key since it was pressed (part of a later clear).
    private var deletedThisPress = ""

    private var isSecureField: Bool { textDocumentProxy.isSecureTextEntry == true }
    private var isT9: Bool { layoutKind == .t9 && chinese && !isSecureField && page == .letters }
    private var schemaID: String { layoutKind == .t9 ? "wanxiang_t9" : "wanxiang" }
    private var isComposing: Bool { snapshot.isComposing }
    /// Translation is for ordinary text: never for passwords, numbers, addresses or links.
    private var fieldAllowsTranslation: Bool {
        guard !isSecureField else { return false }
        switch textDocumentProxy.keyboardType ?? .default {
        case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad, .emailAddress, .URL: return false
        default: return true
        }
    }
    private var isTranslating: Bool { translator.isOn && fieldAllowsTranslation }
    private var hasDraft: Bool { isTranslating && translator.hasDraft }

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
        engine.setTraditional(settings.input.traditional)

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

        translator.onChange = { [weak self] in self?.translatorChanged() }
        translator.onCommit = { [weak self] text in self?.insertIntoDocument(text) }

        DarwinNotificationBridge.observe(.settingsChanged)
        DarwinNotificationBridge.observe(.deployed)
        DarwinNotificationBridge.observe(.aiChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(aiDidChange),
                                               name: CrossProcessNotification.aiChanged.name, object: nil)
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
        hasAccess = hasFullAccess && AppGroup.isAccessible
        if hasAccess {
            settings = AYSettings.load()
            FontRegistry.registerAll()
            if engine.traditional != settings.input.traditional {
                engine.setTraditional(settings.input.traditional)
            }
            UserDefaults(suiteName: AppGroup.identifier)?.set(Date().timeIntervalSince1970, forKey: AppGroup.keyboardSeenKey)
        }
        feedback.configure(settings.keyboard, fullAccess: hasFullAccess)
        applyFieldTraits(force: true)
        if translator.isOn { translator.reload() }
        translatorChanged()
        updateHeight()
        updateAutoShift()
        refreshLayout()
        if engine.isStale { engine.reload(hasAccess: hasAccess) }
        else { engine.start(schema: schemaID, hasAccess: hasAccess) }
        sync.keyboardAppeared(settings: settings, hasAccess: hasAccess)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        root?.keys.cancelAllTouches()
        sync.cancel()
        translator.stopWaiting()
        root?.setChoosing(false, animated: false)
        pendingKeys.removeAll()
        if isComposing {
            engine.clear()
            refreshSnapshot()
        }
        root?.setExpanded(false, animated: false)
        root?.setClipboardOpen(false, animated: false)
        root?.setEditing(false, animated: false)
        sync.dismissSuggestion()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        clearedText = ""
        deletedThisPress = ""
        if !isComposing, snapshot.candidates.count > 40 {
            snapshot = RimeSnapshot()
            root?.update(snapshot: snapshot)
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in self.updateHeight() })
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        // The text changed under the user (another field, a sent message): drop the input. Slow
        // apps report our own edits late, so never while typing or it would lose letters.
        if CACurrentMediaTime() - max(lastSelfEditTime, lastKeyTime) > 1 {
            translator.stopWaiting()
            if isComposing {
                engine.clear()
                refreshSnapshot()
            }
        }
        applyFieldTraits(force: false)
        if let root, root.isTranslating != isTranslating { translatorChanged() }
        updateAutoShift()
        refreshLayout()
    }

    // MARK: wiring

    private func wire(_ root: KeyboardRootView) {
        root.keys.onAction = { [weak self] action in self?.handle(action) }
        root.keys.onKeyDown = { [weak self] model in self?.feedback.keyDown(model) }
        root.keys.onPress = { [weak self] model in
            if model.action == .backspace { self?.deletedThisPress = "" }
        }
        root.keys.onCursorModeChange = { [weak self] active in
            if active { self?.feedback.selectionPulse() }
        }
        root.keys.onCursorMove = { [weak self] offset in
            self?.moveCursorHorizontal(steps: offset)
        }
        root.keys.onCursorMoveVertical = { [weak self] offset in
            guard let self, !self.isComposing else { return }
            for _ in 0..<abs(offset) {
                self.moveVertically(up: offset < 0)
            }
        }
        root.keys.onShiftChordEnd = { [weak self] in
            guard let self, self.shift == .on else { return }
            self.shift = .off
            self.shiftIsAuto = false
            self.refreshLayout()
        }
        root.keys.onGlobe = { [weak self] view, event in
            guard let self, let event else { return }
            self.handleInputModeList(from: view, with: event)
        }
        root.keys.onSideListSelect = { [weak self] index in self?.sideListSelected(index) }
        root.bar.onSelect = { [weak self] index in self?.selectCandidate(index) }
        root.bar.onLoadMore = { [weak self] in self?.loadMoreCandidates() }
        root.bar.onDeleteCandidate = { [weak self] index in self?.deleteCandidate(index) }
        root.bar.onToolbar = { [weak self] item in
            guard let self else { return }
            self.feedback.keyDown(KeyModel(action: .none))
            switch item {
            case .toggleLayout: self.toggleLayout()
            case .traditional: self.toggleTraditional()
            case .translate: self.toggleTranslate()
            case .dismiss: self.dismissKeyboard()
            case .clipboard: self.toggleClipboard()
            case .edit: self.toggleEditing()
            case .suggestion: self.pasteSuggestion()
            case .dismissSuggestion: self.sync.dismissSuggestion()
            }
        }
        root.strip.onAction = { [weak self] action in
            guard let self else { return }
            self.feedback.keyDown(KeyModel(action: .none))
            switch action {
            case .choose: self.toggleTranslateChoices()
            case .insert:
                if self.isComposing { self.commitHighlighted() }
                self.translator.commit()
            case .insertOriginal:
                if self.isComposing { self.commitHighlighted() }
                self.translator.commitOriginal()
            case .retry: self.translator.retry()
            }
        }
        root.choices.onLanguage = { [weak self] id in
            self?.translator.use(language: id)
            self?.root?.setChoosing(false, animated: true)
        }
        root.choices.onService = { [weak self] id in
            self?.translator.use(service: id)
            self?.updateTranslateChoices()
        }
        root.edit.onFeedback = { [weak self] in self?.feedback.keyDown(KeyModel(action: .none)) }
        root.edit.onCommand = { [weak self] command in self?.edit(command) }
        root.clipboard.onRemoveLocal = { item in LocalClipboard.remove(item) }
        root.clipboard.onCaptureLocal = { [weak self] in
            guard let self, self.hasAccess else { return }
            if LocalClipboard.isSensitivePasteboard() {
                self.root?.clipboard.flash("剪贴板包含受保护内容，已跳过")
                return
            }
            let captured = LocalClipboard.capture()
            self.reloadClipboardPanel()
            self.root?.clipboard.flash(captured ? "已读取当前剪贴板" : "剪贴板里没有新的文字")
        }
        root.clipboard.onClearLocal = { [weak self] in
            LocalClipboard.clear()
            self?.reloadClipboardPanel()
        }
        root.clipboard.onPick = { [weak self] text in
            guard let self else { return }
            self.insertIntoDocument(text)   // pasted text stays as it is, translating or not
            self.root?.setClipboardOpen(false, animated: true)
            self.updateAutoShift()
            self.refreshLayout()
        }
        root.clipboard.onClose = { [weak self] in
            self?.root?.setClipboardOpen(false, animated: true)
            self?.refreshLayout()
        }
        root.clipboard.onSend = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let message = await self.sync.sendPasteboard()
                self.root?.clipboard.flash(message)
            }
        }
        root.panel.onSelect = { [weak self] index in self?.selectCandidate(index) }
        root.panel.onLoadMore = { [weak self] in self?.loadMoreCandidates() }
        root.panel.onDeleteCandidate = { [weak self] index in self?.deleteCandidate(index) }
        root.panel.onBackspace = { [weak self] in self?.handle(.backspace) }
        root.panel.onReinput = { [weak self] in self?.handle(.reinput) }
    }

    // MARK: field traits

    private func applyFieldTraits(force: Bool) {
        let secure = isSecureField
        let kbType = textDocumentProxy.keyboardType ?? .default
        guard force || secure != lastSecure || kbType != lastKeyboardType else { return }
        lastSecure = secure
        lastKeyboardType = kbType

        if secure {
            pendingKeys.removeAll()
            if isComposing {
                engine.clear()
                refreshSnapshot()
            }
            chinese = false
            page = .letters
            shift = .off
            shiftIsAuto = false
            return
        }

        switch kbType {
        case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad:
            chinese = false
            page = .numbers
            shift = .off
            shiftIsAuto = false
        case .emailAddress, .URL, .asciiCapable:
            chinese = false
            page = .letters
            shift = .off
            shiftIsAuto = false
        default:
            chinese = preferredChinese
            page = .letters
        }
    }

    // MARK: appearance

    private func makeStyle() -> KeyboardStyle {
        KeyboardStyle.make(settings: settings, traits: traitCollection,
                           keyboardAppearance: textDocumentProxy.keyboardAppearance)
    }

    private func layoutContext() -> LayoutContext {
        var c = LayoutContext()
        c.chinese = chinese && !isSecureField
        c.page = page
        c.symbolsReturn = symbolsReturn
        c.shift = shift
        c.t9 = layoutKind == .t9
        c.needsGlobe = needsInputModeSwitchKey
        c.keyboardType = textDocumentProxy.keyboardType ?? .default
        if c.chinese && isComposing {
            c.returnTitle = "确认"
            c.returnAccented = false
            c.returnEnabled = true
        } else if hasDraft {
            if case .failed = translator.state { c.returnTitle = "原文" } else { c.returnTitle = "译文" }
            c.returnAccented = true
            c.returnEnabled = true
        } else {
            let r = ReturnKeyTitle.title(for: textDocumentProxy.returnKeyType ?? .default, chinese: c.chinese)
            c.returnTitle = r.title
            c.returnAccented = r.accented
            if textDocumentProxy.enablesReturnKeyAutomatically == true {
                c.returnEnabled = textDocumentProxy.hasText
            } else {
                c.returnEnabled = true
            }
        }
        return c
    }

    private func refreshLayout() {
        guard let root else { return }
        root.update(style: makeStyle(), layout: KeyboardLayouts.make(layoutContext()),
                    showPinyin: settings.appearance.showPinyin)
        root.keys.calloutsEnabled = settings.keyboard.keyPopup
        root.keys.cursorDragEnabled = true
        root.bar.toolbarAlignment = settings.keyboard.toolbarAlignment
        root.bar.setToolbar(t9: layoutKind == .t9, traditional: settings.input.traditional, translating: isTranslating,
                            editing: root.isEditing, clipboardOpen: root.isClipboardOpen,
                            message: bannerMessage(), suggestion: sync.suggestion?.text)
        refreshSideList()
    }

    private func refreshSideList() {
        guard let root else { return }
        if page == .numbers {
            sideItems = KeyboardLayouts.numberSymbols(chinese: chinese && !isSecureField)
        } else if isT9 {
            sideItems = isComposing ? T9Pinyin.choices(forInput: snapshot.input) : T9Pinyin.idlePunctuation
        } else {
            return
        }
        root.keys.sideList.setItems(sideItems)
    }

    private func bannerMessage() -> String? {
        if isSecureField { return nil }
        if !hasFullAccess { return "开启「完全访问」后可使用中文输入" }
        if engine.isSwitching { return nil }
        switch engine.status {
        case .noAccess: return "无法读取共享数据，请重新开启「完全访问」"
        case .notDeployed: return "请先打开「月影输入法」App 完成初始化"
        case .loading: return "正在加载词库…"
        case .failed: return "词库加载失败，请在 App 的「词库与热词」里重建"
        case .idle, .ready: return nil
        }
    }

    private func updateHeight() {
        guard let root else { return }
        let landscape = traitCollection.verticalSizeClass == .compact
            || (UIDevice.current.userInterfaceIdiom == .pad && view.bounds.width > view.bounds.height && view.bounds.width > 0)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let h = root.preferredHeight(isLandscape: landscape, isPad: isPad)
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
        if engine.traditional != settings.input.traditional { engine.setTraditional(settings.input.traditional) }
        refreshLayout()
        updateHeight()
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

    private func toggleClipboard() {
        guard let root else { return }
        if root.isClipboardOpen {
            root.setClipboardOpen(false, animated: true)
            refreshLayout()
            return
        }
        sync.dismissSuggestion()
        if isComposing { commitHighlighted() }
        if hasAccess { LocalClipboard.capture() }
        reloadClipboardPanel()
        root.setClipboardOpen(true, animated: true)
        if sync.isPaired && settings.sync.clipboard { sync.reloadClipboard() }
        refreshLayout()
    }

    private func reloadClipboardPanel() {
        guard let root else { return }
        root.clipboard.update(local: hasAccess ? LocalClipboard.load() : [], fullAccess: hasAccess)
        root.clipboard.setComputer(available: sync.isPaired && settings.sync.clipboard)
        root.clipboard.update(computerName: sync.computerName, items: sync.items, state: sync.panelState)
    }

    // MARK: AI translation

    @objc private func aiDidChange() {
        guard hasAccess, translator.isOn else { return }
        translator.reload()
    }

    private func toggleTranslate() {
        if translator.isOn {
            if isComposing { commitHighlighted() }
            insertIntoDocument(translator.turnOff())
            return
        }
        guard hasFullAccess else { toast("需要开启「完全访问」"); return }
        guard fieldAllowsTranslation else { toast("这个输入框不翻译"); return }
        translator.reload()
        guard translator.canTranslate else { toast("请先在 App 的「AI 翻译」里添加服务"); return }
        translator.turnOn()
    }

    private func toggleTranslateChoices() {
        guard let root else { return }
        if isComposing { commitHighlighted() }
        updateTranslateChoices()
        root.setChoosing(!root.isChoosing, animated: true)
    }

    private func updateTranslateChoices() {
        let data = translator.data
        var services = data.visible.map { TranslateChoices.Item(id: $0.id, title: $0.name, selected: $0.id == data.activeID) }
        if data.account {
            services.append(.init(id: AiData.chatGPT, title: "ChatGPT", selected: data.activeID == AiData.chatGPT))
        }
        root?.choices.update(services: services, languages: AiCatalog.shared.languages.map {
            .init(id: $0.id, title: $0.name, selected: $0.id == data.prefs.target)
        })
    }

    private func translatorChanged() {
        guard let root else { return }
        var content = TranslateContent()
        content.language = translator.languageName
        content.source = translator.draft
        content.translation = translator.translation
        content.sending = translator.isWaitingToCommit
        switch translator.state {
        case _ where !translator.hasDraft: content.phase = .empty
        case .idle: content.phase = .typing
        case .translating: content.phase = .translating
        case .ready: content.phase = .ready
        case .failed(let message):
            content.phase = .failed
            content.translation = message
        }
        root.strip.update(content: content)
        if root.isTranslating != isTranslating {
            root.setTranslating(isTranslating, animated: true)
            updateHeight()
        }
        refreshLayout()
    }

    // MARK: 繁简

    private func toggleTraditional() {
        settings.input.traditional.toggle()
        engine.setTraditional(settings.input.traditional)
        if hasAccess { settings.save() }
        refreshSnapshot()
        refreshLayout()
    }

    // MARK: editing panel

    private func toggleEditing() {
        guard let root else { return }
        if isComposing { commitHighlighted() }
        root.setEditing(!root.isEditing, animated: true)
        refreshLayout()
    }

    private func adjustCursor(utf16Offset: Int) {
        guard utf16Offset != 0 else { return }
        lastSelfEditTime = CACurrentMediaTime()
        textDocumentProxy.adjustTextPosition(byCharacterOffset: utf16Offset)
    }

    /// Moves cursor horizontally by `steps` grapheme clusters (or moves preedit caret while composing).
    private func moveCursorHorizontal(steps: Int) {
        guard steps != 0 else { return }
        if isComposing {
            let code = steps < 0 ? RimeKey.left : RimeKey.right
            for _ in 0..<abs(steps) { sendToRime(code) }
            return
        }
        let proxy = textDocumentProxy
        if steps < 0 {
            let before = proxy.documentContextBeforeInput ?? ""
            guard !before.isEmpty else { return }
            let chars = Array(before)
            let take = min(abs(steps), chars.count)
            let utf16 = chars.suffix(take).reduce(0) { $0 + $1.utf16.count }
            adjustCursor(utf16Offset: -utf16)
        } else {
            let after = proxy.documentContextAfterInput ?? ""
            guard !after.isEmpty else { return }
            let chars = Array(after)
            let take = min(steps, chars.count)
            let utf16 = chars.prefix(take).reduce(0) { $0 + $1.utf16.count }
            adjustCursor(utf16Offset: utf16)
        }
    }

    private func edit(_ command: EditPanel.Command) {
        let proxy = textDocumentProxy
        switch command {
        case .left: moveCursorHorizontal(steps: -1)
        case .right: moveCursorHorizontal(steps: 1)
        case .up: moveVertically(up: true)
        case .down: moveVertically(up: false)
        case .lineStart:
            let before = proxy.documentContextBeforeInput ?? ""
            let slice: Substring
            if let nl = before.lastIndex(of: "\n") {
                slice = before[before.index(after: nl)...]
            } else {
                slice = before[...]
            }
            adjustCursor(utf16Offset: -slice.utf16.count)
        case .lineEnd:
            let after = proxy.documentContextAfterInput ?? ""
            let slice: Substring
            if let nl = after.firstIndex(of: "\n") {
                slice = after[..<nl]
            } else {
                slice = after[...]
            }
            adjustCursor(utf16Offset: slice.utf16.count)
        case .documentStart:
            var prev = ""
            for _ in 0..<100 {
                guard let before = proxy.documentContextBeforeInput, !before.isEmpty, before != prev else { break }
                prev = before
                adjustCursor(utf16Offset: -before.utf16.count)
            }
        case .documentEnd:
            var prev = ""
            for _ in 0..<100 {
                guard let after = proxy.documentContextAfterInput, !after.isEmpty, after != prev else { break }
                prev = after
                adjustCursor(utf16Offset: after.utf16.count)
            }
        case .copy, .cut:
            guard let text = proxy.selectedText, !text.isEmpty else {
                toast("先在文本中选中文字")
                return
            }
            guard hasFullAccess else { toast("需要开启「完全访问」"); return }
            UIPasteboard.general.string = text
            if hasAccess && !isSecureField {
                LocalClipboard.add(text)
                LocalClipboard.capture()
            }
            if command == .cut {
                lastSelfEditTime = CACurrentMediaTime()
                proxy.deleteBackward()
            }
            toast(command == .cut ? "已剪切" : "已复制")
        case .paste:
            guard hasFullAccess else { toast("需要开启「完全访问」"); return }
            guard let text = UIPasteboard.general.string, !text.isEmpty else { toast("剪贴板是空的"); return }
            insertIntoDocument(text)
        case .delete:
            lastSelfEditTime = CACurrentMediaTime()
            proxy.deleteBackward()
        case .newline:
            insertIntoDocument("\n")
        case .close:
            root?.setEditing(false, animated: true)
            refreshLayout()
        }
        updateAutoShift()
    }

    /// Moves to the same column on the previous or next line using UTF-16 offsets.
    private func moveVertically(up: Bool) {
        let proxy = textDocumentProxy
        let before = Array(proxy.documentContextBeforeInput ?? "")
        let lineStart = (before.lastIndex(of: "\n").map { $0 + 1 }) ?? 0
        let column = before.count - lineStart
        if up {
            guard lineStart > 0 else {
                let utf16 = before.reduce(0) { $0 + $1.utf16.count }
                adjustCursor(utf16Offset: -utf16)
                return
            }
            let previousEnd = lineStart - 1                       // the newline ending the previous line
            let previousStart = (before[..<previousEnd].lastIndex(of: "\n").map { $0 + 1 }) ?? 0
            let target = previousStart + min(column, previousEnd - previousStart)
            let utf16 = before[target...].reduce(0) { $0 + $1.utf16.count }
            adjustCursor(utf16Offset: -utf16)
        } else {
            let after = Array(proxy.documentContextAfterInput ?? "")
            guard let newline = after.firstIndex(of: "\n") else {
                let utf16 = after.reduce(0) { $0 + $1.utf16.count }
                adjustCursor(utf16Offset: utf16)
                return
            }
            let nextStart = newline + 1
            let nextEnd = after[nextStart...].firstIndex(of: "\n") ?? after.count
            let target = nextStart + min(column, nextEnd - nextStart)
            let utf16 = after[..<target].reduce(0) { $0 + $1.utf16.count }
            adjustCursor(utf16Offset: utf16)
        }
    }

    private func toast(_ text: String) {
        root?.showToast(text)
    }

    private func pasteSuggestion() {
        guard let item = sync.suggestion else { return }
        if isComposing { commitHighlighted() }
        insertIntoDocument(item.text)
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
        lastKeyTime = CACurrentMediaTime()
        if sync.suggestion != nil { sync.dismissSuggestion() }
        if action != .space { lastSpaceTap = 0 }
        switch action {
        case .character(let s): typeCharacter(s)
        case .t9Digit(let d):
            if let ch = d.first, let code = RimeKey.code(for: ch) { sendToRime(code) }
        case .t9Separator:
            if isComposing { sendToRime(0x27) }
            else { insert("，") }
        case .backspace:
            if !pendingKeys.isEmpty && !engine.isReady {
                pendingKeys.removeLast()
            } else if isComposing {
                sendToRime(RimeKey.backSpace)
            } else if hasDraft {
                translator.deleteBackward()
            } else {
                if let last = textDocumentProxy.documentContextBeforeInput?.last {
                    deletedThisPress = String(last) + deletedThisPress
                }
                lastSelfEditTime = CACurrentMediaTime()
                textDocumentProxy.deleteBackward()
            }
            updateAutoShift()
        case .clearAll: clearAll()
        case .restoreDeleted: restoreDeleted()
        case .space: typeSpace()
        case .returnKey: typeReturn()
        case .shift: tapShift()
        case .page(let p): switchPage(p)
        case .toggleLanguage: toggleLanguage()
        case .nextKeyboard: advanceToNextInputMode()
        case .reinput:
            pendingKeys.removeAll()
            if isComposing { engine.clear(); refreshSnapshot() }
        case .none: break
        }
    }

    /// Swipe up on delete: the composition, or everything before the cursor.
    private func clearAll() {
        defer { deletedThisPress = "" }
        pendingKeys.removeAll()
        if isComposing {
            engine.clear()
            refreshSnapshot()
            return
        }
        if hasDraft {
            clearedText = translator.takeDraft()
            clearedDraft = true
            return
        }
        var removed = ""
        var prevBefore = ""
        // The proxy only exposes part of the document at a time; stop if the host does not advance.
        for _ in 0..<200 {
            guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty, before != prevBefore else { break }
            prevBefore = before
            lastSelfEditTime = CACurrentMediaTime()
            for _ in before { textDocumentProxy.deleteBackward() }
            removed = before + removed
        }
        removed += deletedThisPress
        if !removed.isEmpty {
            clearedText = removed
            clearedDraft = false
        }
        updateAutoShift()
    }

    /// Swipe down on delete: put back what the last clear or held delete removed.
    private func restoreDeleted() {
        if isComposing {
            deletedThisPress = ""
            return
        }
        let toRestore = clearedText.isEmpty ? deletedThisPress : (clearedText + deletedThisPress)
        deletedThisPress = ""
        guard !toRestore.isEmpty else { return }
        if clearedDraft { insert(toRestore) } else { insertIntoDocument(toRestore) }
        clearedText = ""
        clearedDraft = false
        updateAutoShift()
    }

    /// Typed text: into the draft while translating, otherwise into the document.
    private func insert(_ text: String) {
        guard !text.isEmpty else { return }
        if isTranslating {
            if translator.accept(text) { return }
            if translator.hasDraft {   // too long for one translation
                translator.commitOriginal()
                toast("内容太长，已直接输入原文")
            }
        }
        insertIntoDocument(text)
    }

    private func insertIntoDocument(_ text: String) {
        guard !text.isEmpty else { return }
        lastSelfEditTime = CACurrentMediaTime()
        textDocumentProxy.insertText(text)
    }

    private func typeCharacter(_ s: String) {
        let useChinese = chinese && !isSecureField
        if useChinese, page == .letters, s.count == 1, let ch = s.first, ch.isASCII, ch.isLetter {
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

        if useChinese && isComposing { commitHighlighted() }
        var text = s
        if !useChinese, page == .letters, shift != .off { text = s.uppercased() }
        insert(text)
        consumeShift()
        updateAutoShift()
    }

    private func typeSpace() {
        let useChinese = chinese && !isSecureField
        if useChinese && isComposing {
            if settings.input.spaceSelectsFirst {
                sendToRime(RimeKey.space, fallbackInsert: false)
            } else {
                let raw = snapshot.input
                engine.clear()
                insert(raw)
                refreshSnapshot()
            }
            return
        }
        if hasDraft {
            insert(" ")
            updateAutoShift()
            return
        }
        let now = CACurrentMediaTime()
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if !useChinese, !isSecureField, now - lastSpaceTap < 0.4, before.hasSuffix(" "),
           let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
            lastSelfEditTime = CACurrentMediaTime()
            textDocumentProxy.deleteBackward()
            insert(". ")
            lastSpaceTap = 0
        } else {
            insert(" ")
            lastSpaceTap = now
        }
        if page == .symbols, !useChinese {
            page = .letters
            refreshLayout()
        }
        updateAutoShift()
    }

    private func typeReturn() {
        if isComposing {
            if isT9 {
                commitHighlighted()
            } else {
                let raw = snapshot.input
                engine.clear()
                insert(raw)
                refreshSnapshot()
            }
            return
        }
        if hasDraft { translator.commit() } else { insertIntoDocument("\n") }
        updateAutoShift()
    }

    private func tapShift() {
        let now = CACurrentMediaTime()
        switch shift {
        case .locked: shift = .off
        case .on: shift = (now - lastShiftTap < 0.35 && !shiftIsAuto) ? .locked : .off
        case .off: shift = (now - lastShiftTap < 0.35) ? .locked : .on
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
        guard !isSecureField, !chinese, page == .letters, shift != .locked else { return }
        let before = hasDraft ? translator.draft : textDocumentProxy.documentContextBeforeInput ?? ""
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
        if p == .symbols && page != .symbols { symbolsReturn = page }
        page = p
        if p == .letters { updateAutoShift() }
        refreshLayout()
    }

    private func toggleLanguage() {
        guard !isSecureField else {
            toast("密码框仅支持英文输入")
            return
        }
        pendingKeys.removeAll()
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
        preferredChinese = chinese
        page = .letters
        shift = .off
        shiftIsAuto = false
        updateAutoShift()
        refreshLayout()
    }

    private func toggleLayout() {
        pendingKeys.removeAll()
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

    private func sendToRime(_ code: Int32, mask: Int32 = 0, fallbackInsert: Bool = true) {
        guard engine.isReady else {
            if engine.status == .loading { pendingKeys.append(code) }
            return
        }
        let handled = engine.process(code, mask: mask)
        if let commit = engine.takeCommit() { insert(commit) }
        if !handled && fallbackInsert {
            switch code {
            case RimeKey.returnKey: insertIntoDocument("\n")
            case RimeKey.backSpace:
                lastSelfEditTime = CACurrentMediaTime()
                textDocumentProxy.deleteBackward()
            case 0x20..<0x7f:
                if let scalar = Unicode.Scalar(UInt32(code)) { insert(String(Character(scalar))) }
            default: break
            }
        }
        refreshSnapshot()
    }

    /// Commits multi-segment compositions cleanly by selecting the highlighted candidate
    /// until Rime finishes composing, falling back to raw input if no candidate exists.
    private func commitHighlighted() {
        var safety = 0
        while isComposing && safety < 16 {
            safety += 1
            guard let target = snapshot.candidates.first(where: { $0.index == snapshot.highlighted })
                    ?? snapshot.candidates.first else {
                let raw = snapshot.input
                engine.clear()
                insert(raw)
                refreshSnapshot()
                return
            }
            let beforeInput = snapshot.input
            selectCandidate(target.index)
            if isComposing && snapshot.input == beforeInput { break }
        }
    }

    private func selectCandidate(_ index: Int) {
        engine.selectCandidate(index)
        if let commit = engine.takeCommit() { insert(commit) }
        refreshSnapshot()
    }

    private func deleteCandidate(_ index: Int) {
        guard engine.isReady else { return }
        if engine.deleteCandidate(index) {
            feedback.selectionPulse()
            refreshSnapshot()
            toast("已删除自造词")
        } else {
            toast("系统词条无法删除")
        }
    }

    private func loadMoreCandidates() {
        guard isComposing, snapshot.hasMoreCandidates, engine.isReady else { return }
        let batch = engine.loadMoreCandidates(from: snapshot.candidates.count, limit: 60)
        guard !batch.items.isEmpty else {
            snapshot.hasMoreCandidates = false
            return
        }
        snapshot.candidates.append(contentsOf: batch.items)
        snapshot.hasMoreCandidates = batch.hasMore
        root?.update(snapshot: snapshot)
    }

    private func sideListSelected(_ index: Int) {
        guard index < sideItems.count else { return }
        let item = sideItems[index]
        if isComposing, page == .letters {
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
        translator.isComposing = isComposing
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
