import UIKit
import os

/// Input view that lets `UIDevice.playInputClick()` work.
final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

final class KeyboardViewController: UIInputViewController, KeyboardEngineUser {
    private var settings = AYSettings()
    private var root: KeyboardRootView?
    private let engine = KeyboardEngine.shared
    private let sync = KeyboardSync()
    private let cloud = KeyboardCloud.shared
    private let translator = KeyboardTranslator()
    private let feedback = KeyFeedback()
    private var heightConstraint: NSLayoutConstraint?

    private var language = Language.chinese
    private var chinese: Bool { language == .chinese }
    private var preferredLanguage = Language.chinese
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
    /// We typed something and nobody has taken it away since: there is text, whatever the app says.
    private var wroteText = false
    /// How the return key looks now, and the next look at whether that is still right.
    private var returnShown = true
    private var globeShown = false
    private var returnCheck: DispatchWorkItem?
    private var layoutKind: AYSettings.Layout = .qwerty
    private var snapshot = RimeSnapshot()
    private var sideItems: [String] = []
    /// Typed while the engine was not ready.
    private enum Pending { case key(Int32), text(String), space }
    private var pendingKeys: [Pending] = []
    private var reloadWhenIdle = false
    private var hasAccess = false
    /// Text removed by the last swipe-up on delete, for swipe-down to restore.
    private var clearedText = ""
    private var clearedDraft = false
    /// Characters deleted by the delete key since it was pressed (part of a later clear).
    private var deletedThisPress = ""

    /// The pinyin now in the text field (拼音显示在输入框), and the caret in it.
    private var marked = ""
    private var markedCaret = 0
    private let edits = EditOrder()
    /// While a word is being taken for text that goes in together with it, see `takeWord`.
    private var held: String?
    /// Words offered after the last one, and what was typed since the last break: `run` is the end
    /// of the text, `lastWord` the last word.
    private var nextWords: [String] = []
    private var run = ""
    private var lastWord = ""
    private var history = WordHistory()
    private var historyLoaded = false
    private var unsavedWords = 0
    /// The text around the caret, ahead of what the app reports, and the text chosen with 选择.
    private var mirror = TextMirror()
    private var preceding = Preceding()
    /// Spanish: the text in front of the caret, what space replaces and what was put right just now.
    private var latin = LatinTyping()
    private var latinReplaces = false
    private var latinUndo: (typed: String, written: String)?
    private var latinSpace = false                // the last space came with a suggestion
    private var latinKept = Set<String>()         // put back by the user: not corrected again
    private var selection: TextSelection? { didSet { selectionChanged(from: oldValue) } }
    private var caretTask: Task<Void, Never>?
    private var waitingSteps = 0

    /// The pairs we typed whose second half is still behind the caret, innermost last. `typed`: what
    /// came between the halves, nil once the caret was moved. Apps tell late what they contain.
    private struct OpenPair { var open: Character, close: Character, typed: String? }
    private var openPairs: [OpenPair] = []
    /// 自动排版: the spaces it added in front of the caret, and where none is wanted.
    private var spaces = AddedSpaces()
    /// The punctuation above the number keypad was closed with ✕ (until the next time it opens).
    private var symbolRowClosed = false

    private var isSecureField: Bool { textDocumentProxy.isSecureTextEntry == true }
    private var isT9: Bool { layoutKind == .t9 && chinese && !isSecureField && page == .letters }
    private var schemaID: String { layoutKind == .t9 ? "wanxiang_t9" : "wanxiang" }
    var isComposing: Bool { snapshot.isComposing }
    /// Translation is for ordinary text: never for passwords, numbers, addresses or links.
    private var fieldAllowsTranslation: Bool {
        guard !isSecureField else { return false }
        switch textDocumentProxy.keyboardType ?? .default {
        case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad, .emailAddress, .URL: return false
        default: return true
        }
    }
    private var isTranslating: Bool { translator.isOn && fieldAllowsTranslation }
    /// 自动排版 is for sentences: addresses, names of accounts and what is looked for stay as they are typed.
    private var typesets: Bool {
        guard settings.input.typeset, fieldAllowsTranslation, !isTranslating else { return false }
        switch textDocumentProxy.keyboardType ?? .default {
        case .webSearch, .asciiCapable, .namePhonePad: return false
        default: break
        }
        switch textDocumentProxy.returnKeyType ?? .default {
        case .search, .google, .yahoo, .go, .route: return false
        default: return true
        }
    }
    /// While translating the words wait in the strip, so the pinyin stays with them.
    private var showsPinyinInBar: Bool { settings.appearance.showPinyin || isTranslating }
    /// `hasFullAccess` is about extensions; the test page of the app runs this keyboard too.
    private var fullAccess: Bool { hasFullAccess || Bundle.main.bundlePath.hasSuffix(".app") }
    private var hasDraft: Bool { isTranslating && translator.hasDraft }

    // MARK: lifecycle

    override func loadView() {
        let v = KeyboardInputView(frame: .zero, inputViewStyle: .keyboard)
        v.allowsSelfSizing = true
        view = v
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        hasAccess = fullAccess && AppGroup.isAccessible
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

        feedback.configure(settings.keyboard, fullAccess: fullAccess)
        sync.onChange = { [weak self] in self?.syncChanged() }
        sync.onNotice = { [weak self] text in self?.toast(text) }
        sync.mergeDictionary = {
            guard await KeyboardEngine.shared.mergeWhenIdle() else { return false }
            KeyboardCloud.shared.changed()
            return true
        }

        translator.onChange = { [weak self] in self?.translatorChanged() }
        translator.onCommit = { [weak self] text in self?.insertIntoDocument(text) }
        Task.detached(priority: .utility) {   // ready before the first key
            _ = Prediction.letters
            _ = Prediction.words
            _ = Prediction.faces
            _ = Prediction.spanish
            _ = Prediction.spanishLetters
        }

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
        lastKeyTime = CACurrentMediaTime()   // somebody is about to type
        wroteText = false
        if !engine.serves(self) {
            engine.serve(self)
            forgetWord()
        }
        hasAccess = fullAccess && AppGroup.isAccessible
        if hasAccess {
            settings = AYSettings.load()
            FontRegistry.registerAll()
            if engine.traditional != settings.input.traditional {
                engine.setTraditional(settings.input.traditional)
            }
            if !historyLoaded || !settings.input.nextWords { loadHistory() }
            UserDefaults(suiteName: AppGroup.identifier)?.set(Date().timeIntervalSince1970, forKey: AppGroup.keyboardSeenKey)
        }
        feedback.configure(settings.keyboard, fullAccess: fullAccess)
        applyFieldTraits(force: true)
        latin.reset()
        hearText()
        if translator.isOn { translator.reload() }
        translatorChanged()
        updateHeight()
        updateAutoShift()
        refreshLayout()
        if engine.isStale { engine.reload(hasAccess: hasAccess) }
        else { engine.start(schema: schemaID, hasAccess: hasAccess) }
        applySense()
        sync.keyboardAppeared(settings: settings, hasAccess: hasAccess)
        cloud.appeared(hasAccess: hasAccess)
        showCandidates()   // the field before may have left something in the bar
        deliverTouchesAtOnce()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }

    /// Only now the keyboard knows whether it is dark: before, it still has the light look it was
    /// created with, and iOS does not report the first change.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        refreshStyle()
    }

    /// iOS may find out late, or change its mind, whether the keyboard has to have a globe: iPads and
    /// iPhones with a Home button draw none of their own.
    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        refreshGlobe()
    }

    private func refreshGlobe() {
        if root != nil, needsInputModeSwitchKey != globeShown { refreshLayout() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refreshStyle()
        deliverTouchesAtOnce()
    }

    /// The colours always fit the background, which the system draws.
    private func refreshStyle() {
        guard let root, view.window != nil, !root.fits(makeStyle()) else { return }
        refreshLayout()
        translatorChanged()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshStyle()
        refreshGlobe()
        deliverTouchesAtOnce()
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
    }

    /// iOS holds touches near the left and right edge back until it knows that they are no edge
    /// swipe, and may keep them: Q, A, P or the arrows would answer late or not at all. These
    /// gestures are the system's, on the views around the keyboard, and come back at any time.
    private func deliverTouchesAtOnce() {
        var next: UIView? = view.superview
        while let above = next {
            for gesture in above.gestureRecognizers ?? []
            where gesture.delaysTouchesBegan || gesture.delaysTouchesEnded || gesture is UIScreenEdgePanGestureRecognizer {
                gesture.delaysTouchesBegan = false
                gesture.delaysTouchesEnded = false
                gesture.cancelsTouchesInView = false
            }
            next = above.superview
        }
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.left, .right] }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        root?.keys.cancelAllTouches()
        edits.finish()
        sync.keyboardDisappeared()
        // The next keyboard may be there before this one is gone.
        let isLast = engine.serves(self)
        if isLast { cloud.disappeared() }
        translator.stopWaiting()
        root?.setChoosing(false, animated: false)
        pendingKeys.removeAll()
        endRun()
        cancelSelection()
        if !isLast {
            forgetWord()
        } else if isComposing {
            engine.clear()
            refreshSnapshot()
        }
        saveHistory()
        if hasAccess { KeyboardSense.shared.report() }
        root?.setExpanded(false, animated: false)
        root?.setClipboardOpen(false, animated: false)
        root?.setEditing(false, animated: false)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        clearedText = ""
        deletedThisPress = ""
        KeyboardSense.shared.close()
        if !isComposing, snapshot.candidates.count > 40 {
            snapshot = RimeSnapshot()
            showCandidates()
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
            wroteText = false
            // The pinyin stopped being ours when the caret left it; clearing it now could hit
            // text that the user has just selected.
            marked = ""
            cancelSelection()
            endRun()
            forgetPairs()
            if isComposing {
                engine.clear()
                refreshSnapshot()
            }
        }
        let pageBefore = page
        applyFieldTraits(force: false)
        hearText()
        if let root, root.isTranslating != isTranslating { translatorChanged() }
        updateAutoShift()
        refreshLayout()
        checkReturnKey(now: false)
        // The punctuation follows the text, and goes when another field brings the letters back.
        if page == .numbers || page != pageBefore { showCandidates() }
    }

    // MARK: wiring

    private func wire(_ root: KeyboardRootView) {
        root.keys.onAction = { [weak self] action in self?.handle(action) }
        root.keys.onKeyDown = { [weak self] model in self?.feedback.keyDown(model) }
        root.keys.onPress = { [weak self] model in
            self?.deliverTouchesAtOnce()   // for the next finger
            if model.action == .backspace { self?.deletedThisPress = "" }
        }
        root.keys.onDisabledKey = { [weak self] in self?.refreshLayout() }   // apps tell late that there is text
        root.keys.onCursorModeChange = { [weak self] active in
            if active { self?.feedback.selectionPulse() }
        }
        root.keys.onCursorMove = { [weak self] offset in
            self?.moveCursorHorizontal(steps: offset)
        }
        root.keys.onCursorMoveVertical = { [weak self] offset in
            guard let self, !self.isComposing else { return }
            for _ in 0..<abs(offset) { self.moveVertically(up: offset < 0) }
        }
        root.keys.onChoice = { [weak self] in self?.feedback.selectionPulse() }
        root.keys.onShiftChordEnd = { [weak self] in
            guard let self, self.shift == .on else { return }
            self.shift = .off
            self.shiftIsAuto = false
            self.refreshLayout()
        }
        root.keys.onGlobe = { [weak self] view, event in self?.handleInputModeList(from: view, with: event) }
        root.keys.onSideListSelect = { [weak self] index in self?.sideListSelected(index) }
        root.keys.letterCosts = { [weak self] in self?.letterCosts() }
        root.bar.onPress = { [weak self] in self?.feedback.keyDown(KeyModel(action: .none)) }
        root.panel.onPress = { [weak self] in self?.feedback.keyDown(KeyModel(action: .none)) }
        root.bar.onSelectNextWord = { [weak self] word in self?.typeNextWord(word) }
        root.bar.onSelectSymbol = { [weak self] symbol in
            guard let self else { return }
            self.lastKeyTime = CACurrentMediaTime()
            self.typeSymbol(self.typeset(symbol, .key))
            self.showCandidates()
        }
        root.bar.onDismissNextWords = { [weak self] in
            guard let self else { return }
            if self.page == .numbers { self.symbolRowClosed = true }
            self.nextWords = []
            self.showCandidates()
        }
        root.bar.onSelect = { [weak self] index in self?.candidateTapped(index) }
        root.bar.onLoadMore = { [weak self] in self?.loadMoreCandidates() }
        root.bar.onDeleteCandidate = { [weak self] index in self?.deleteCandidate(index) }
        root.bar.onToolbar = { [weak self] item in
            guard let self else { return }
            self.feedback.keyDown(KeyModel(action: .none))
            switch item {
            case .settings: self.openApp()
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
        root.clipboard.onRemove = { [weak self] clip in self?.sync.remove(clip) }
        root.clipboard.onRead = { [weak self] in
            guard let self, self.hasAccess else { return }
            self.sync.readClipboard { [weak self] look in
                guard let self else { return }
                let message = switch look {
                case .copied: self.sync.isSharing ? "已读取，其他设备也能看到" : "已读取当前剪贴板"
                case .protected: "剪贴板包含受保护内容，已跳过"
                case .denied: "没有粘贴权限"
                case .nothing: "剪贴板里没有新的文字"
                }
                self.reloadClipboardPanel()
                self.root?.clipboard.flash(message)
            }
            self.sync.reconnect()
        }
        root.clipboard.onAccess = { [weak self] in
            self?.feedback.keyDown(KeyModel(action: .none))
            self?.openApp(PasteAccess.page)
        }
        root.clipboard.onClear = { [weak self] in
            self?.sync.clear()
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
        root.panel.onSelect = { [weak self] index in self?.candidateTapped(index) }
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
            language = .english
            page = .letters
            shift = .off
            shiftIsAuto = false
            return
        }

        switch kbType {
        case .numberPad, .decimalPad, .phonePad, .asciiCapableNumberPad:
            language = .english
            page = .numbers
            shift = .off
            shiftIsAuto = false
        case .emailAddress, .URL, .asciiCapable:
            language = .english
            page = .letters
            shift = .off
            shiftIsAuto = false
        default:
            language = preferredLanguage
            page = .letters
        }
    }

    // MARK: appearance

    private func makeStyle() -> KeyboardStyle {
        let style = KeyboardStyle.make(settings: settings, traits: traitCollection,
                                       keyboardAppearance: textDocumentProxy.keyboardAppearance)
        #if DEBUG
        noteLook(style.isDark)
        #endif
        return style
    }

    #if DEBUG
    /// Who says that it is dark, each time the answers change.
    private func noteLook(_ dark: Bool) {
        let window = viewIfLoaded?.window
        let look = """
            dark \(dark): keyboard \(traitCollection.userInterfaceStyle.rawValue) \
            view \(viewIfLoaded?.traitCollection.userInterfaceStyle.rawValue ?? -1) \
            window \(window?.traitCollection.userInterfaceStyle.rawValue ?? -1) \
            scene \(window?.windowScene?.traitCollection.userInterfaceStyle.rawValue ?? -1) \
            screen \(window?.windowScene?.screen.traitCollection.userInterfaceStyle.rawValue ?? -1) \
            field \(textDocumentProxy.keyboardAppearance?.rawValue ?? -1)
            """
        guard look != lastLook else { return }
        lastLook = look
        Self.lookLog.notice("look: \(look, privacy: .public)")
    }

    private var lastLook = ""
    private static let lookLog = Logger(subsystem: "com.atlanyuey.ayime", category: "look")
    #endif

    private func layoutContext() -> LayoutContext {
        var c = LayoutContext()
        c.language = isSecureField ? .english : language
        c.page = page
        c.symbolsReturn = symbolsReturn
        c.shift = shift
        c.t9 = layoutKind == .t9
        c.bottomRow = settings.keyboard.bottomRow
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
            let r = ReturnKeyTitle.title(for: textDocumentProxy.returnKeyType ?? .default, language: c.language)
            c.returnTitle = r.title
            c.returnAccented = r.accented
            if textDocumentProxy.enablesReturnKeyAutomatically == true {
                c.returnEnabled = hasText
            } else {
                c.returnEnabled = true
            }
        }
        return c
    }

    private var hasText: Bool {
        wroteText || textDocumentProxy.hasText || textDocumentProxy.documentContextBeforeInput?.isEmpty == false
            || textDocumentProxy.documentContextAfterInput?.isEmpty == false
    }

    /// Many apps let 发送 work only when there is text, and few tell the keyboard about the text it has
    /// typed itself, or they tell late. So look again after every edit: now and a moment later.
    private func checkReturnKey(now: Bool) {
        guard textDocumentProxy.enablesReturnKeyAutomatically == true else { return }
        if now { updateReturnKey() }
        returnCheck?.cancel()
        let later = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.updateReturnKey() } }
        returnCheck = later
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: later)
    }

    private func updateReturnKey() {
        if layoutContext().returnEnabled != returnShown { refreshLayout() }
    }

    private func refreshLayout() {
        guard let root else { return }
        let context = layoutContext()
        returnShown = context.returnEnabled
        globeShown = context.needsGlobe
        root.update(style: makeStyle(), layout: KeyboardLayouts.make(context),
                    showPinyin: showsPinyinInBar)
        root.keys.calloutsEnabled = settings.keyboard.keyPopup
        root.keys.cursorDragEnabled = true
        root.bar.toolbarAlignment = settings.keyboard.toolbarAlignment
        root.bar.setToolbar(t9: layoutKind == .t9, traditional: settings.input.traditional, translating: isTranslating,
                            editing: root.isEditing, clipboardOpen: root.isClipboardOpen,
                            message: selectionMessage() ?? bannerMessage(), suggestion: sync.suggestion?.text)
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
        if !fullAccess { return "开启「完全访问」后可使用中文输入" }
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
        feedback.configure(settings.keyboard, fullAccess: fullAccess)
        if engine.traditional != settings.input.traditional { engine.setTraditional(settings.input.traditional) }
        if !settings.input.nextWords { loadHistory() }
        applySense()
        updateMarkedText()
        refreshLayout()
        updateHeight()
        sync.setupChanged()
    }

    private func applySense() {
        if hasAccess, settings.input.sense { KeyboardSense.shared.open() } else { KeyboardSense.shared.close(again: true) }
    }

    @objc private func dataDidDeploy() {
        guard engine.serves(self) else { return }
        if isComposing { reloadWhenIdle = true } else { engine.reload(hasAccess: hasAccess) }
    }

    /// Seconds since the last key, for what waits until nobody types.
    var pause: Double { viewIfLoaded?.window == nil ? .infinity : CACurrentMediaTime() - lastKeyTime }

    func engineStatusChanged() {
        if engine.isReady, !pendingKeys.isEmpty {
            let keys = pendingKeys
            pendingKeys.removeAll()
            for k in keys {
                switch k {
                case .key(let code): sendToRime(code)
                case .text(let text): typeBehindWord(text)
                case .space: typeSpace()
                }
            }
        }
        refreshLayout()
    }

    // MARK: sync

    private func syncChanged() {
        refreshLayout()
        if page == .numbers { showCandidates() }
        if let root, root.isClipboardOpen { reloadClipboardPanel() }
    }

    private func toggleClipboard() {
        guard let root else { return }
        if root.isClipboardOpen {
            root.setClipboardOpen(false, animated: true)
            refreshLayout()
            return
        }
        sync.hideSuggestion()
        if isComposing { commitHighlighted() }
        sync.readClipboard { [weak self] look in
            if look == .copied { self?.reloadClipboardPanel() }
        }
        reloadClipboardPanel()
        root.setClipboardOpen(true, animated: true)
        sync.reconnect()
        refreshLayout()
    }

    private func reloadClipboardPanel() {
        root?.clipboard.update(sync.clips.map { .init(clip: $0, origin: sync.origin(of: $0)) },
                               summary: sync.summary, fullAccess: hasAccess)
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
        guard fullAccess else { toast("需要开启「完全访问」"); return }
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
        }
        refreshLayout()
        updateHeight()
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
        cancelSelection()
        root.setEditing(!root.isEditing, animated: true)
        refreshLayout()
    }

    private func edit(_ command: EditPanel.Command) {
        switch command {
        case .left: moveCursorHorizontal(steps: -1)
        case .right: moveCursorHorizontal(steps: 1)
        case .up: moveVertically(up: true)
        case .down: moveVertically(up: false)
        case .lineStart: moveCaret { $0.toLineStart }
        case .lineEnd: moveCaret { $0.toLineEnd }
        case .documentStart: moveToEdge(left: true)
        case .documentEnd: moveToEdge(left: false)
        case .select: selection = selection == nil ? TextSelection() : nil
        case .copy, .cut: copySelection(cut: command == .cut)
        case .paste:
            guard fullAccess else { toast("需要开启「完全访问」"); return }
            ClipStore.text { [weak self] text in
                guard let self, self.view.window != nil else { return }
                guard let text, !text.isEmpty else { return self.toast("剪贴板是空的") }
                self.deleteSelection()
                self.insertIntoDocument(text)
                self.updateAutoShift()
            }
        case .delete:
            if !deleteSelection() { deleteOne() }
        case .close:
            cancelSelection()
            root?.setEditing(false, animated: true)
            refreshLayout()
        }
        updateAutoShift()
    }

    // MARK: caret

    /// Moves the caret by characters; while composing, the caret in the pinyin.
    private func moveCursorHorizontal(steps: Int) {
        guard steps != 0 else { return }
        if isComposing {
            let code = steps < 0 ? RimeKey.left : RimeKey.right
            for _ in 0..<abs(steps) { sendToRime(code) }
            return
        }
        if caretTask != nil, selection != nil {   // still finding out what the last press passed
            waitingSteps += steps
            return
        }
        let left = abs(steps) - moveCaret { _ in steps }
        guard left > 0 else { return }
        // Beyond what the app told: it may have more text, for example another paragraph.
        if selection == nil {
            adjustCursor(utf16Offset: steps < 0 ? -left : left)
            mirror.movedBlindly(now: CACurrentMediaTime())
        } else {
            waitingSteps = 0
            caretTask = Task { [weak self] in
                await self?.stepBeyond(left: steps < 0)
                guard let self, !Task.isCancelled else { return }
                self.caretTask = nil
                let more = self.waitingSteps
                self.waitingSteps = 0
                self.moveCursorHorizontal(steps: more)
            }
        }
    }

    private func moveVertically(up: Bool) {
        moveCaret { $0.vertical(up: up) }
    }

    /// Moves the caret as far as `steps` says for the text around it. Returns how far it went.
    @discardableResult
    private func moveCaret(_ steps: (TextMirror) -> Int) -> Int {
        let now = CACurrentMediaTime()
        mirror.sync(before: textDocumentProxy.documentContextBeforeInput,
                    after: textDocumentProxy.documentContextAfterInput, now: now)
        let count = steps(mirror)
        let passed = mirror.move(count, now: now)
        guard !passed.isEmpty else { return 0 }
        let length = passed.reduce(0) { $0 + $1.utf16.count }
        adjustCursor(utf16Offset: count < 0 ? -length : length)
        selection?.moved(over: passed, left: count < 0)
        return passed.count
    }

    private func adjustCursor(utf16Offset: Int) {
        for i in openPairs.indices { openPairs[i].typed = nil }
        guard utf16Offset != 0 else { return }
        spaces.forget()
        preceding.reset()
        latin.reset()
        lastSelfEditTime = CACurrentMediaTime()
        edits.run(.plain) { [textDocumentProxy] in textDocumentProxy.adjustTextPosition(byCharacterOffset: utf16Offset) }
    }

    /// One step over text that the app has not told about; false at the end of the text. Waits for
    /// the app, which tells only after the caret has moved.
    @discardableResult
    private func stepBeyond(left: Bool) async -> Bool {
        let context = { [textDocumentProxy] in
            [textDocumentProxy.documentContextBeforeInput ?? "", textDocumentProxy.documentContextAfterInput ?? ""]
        }
        while CACurrentMediaTime() - lastSelfEditTime < 0.3 {   // the last moves are still on their way
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { return false }
        }
        let old = context()
        // On an empty line of an app that tells about one line only, a step could go unnoticed,
        // and then the wrong text would be cut.
        if selection != nil, old == ["", ""] { return false }
        adjustCursor(utf16Offset: left ? -1 : 1)
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { return false }
            let new = context()
            guard new != old else { continue }
            mirror.reset()
            mirror.sync(before: new[0], after: new[1], now: CACurrentMediaTime())
            // Nothing on that side: the app tells about one line only, and this was the line break.
            selection?.moved(over: [(left ? mirror.after.first : mirror.before.last) ?? "\n"], left: left)
            return true
        }
        return false
    }

    /// To the start or end of the whole text. Apps tell about it piece by piece.
    private func moveToEdge(left: Bool) {
        caretTask?.cancel()
        caretTask = Task { [weak self] in
            var tries = 3   // several empty lines look the same as the end
            for _ in 0..<500 {
                guard let self, !Task.isCancelled else { return }
                if self.moveCaret({ left ? -$0.before.count : $0.after.count }) == 0,
                   await !self.stepBeyond(left: left) {
                    tries -= 1
                    if tries == 0 || self.selection != nil { break }
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
            if !Task.isCancelled { self?.caretTask = nil }
        }
    }

    // MARK: choosing text

    /// iOS gives keyboards no way to select text in an app, so the keyboard remembers what the
    /// caret passed since 选择, shows it above the keys and copies or deletes that.
    private func selectionChanged(from old: TextSelection?) {
        guard selection != old else { return }
        root?.edit.isSelecting = selection != nil
        if selection == nil {
            caretTask?.cancel()
            caretTask = nil
        }
        refreshLayout()
    }

    private func cancelSelection() {
        caretTask?.cancel()
        caretTask = nil
        if selection != nil { selection = nil }
    }

    private func selectionMessage() -> String? {
        guard let selection else { return nil }
        guard !selection.isEmpty else { return "移动光标，选中前面或后面的文字" }
        let flat = selection.text.replacingOccurrences(of: "\n", with: "⏎")
        let shown = flat.count > 24 ? "\(flat.prefix(11))…\(flat.suffix(11))" : flat
        return "已选 \(selection.characters.count) 字：\(shown)"
    }

    private func copySelection(cut: Bool) {
        var text = selection?.text ?? ""
        if text.isEmpty { text = textDocumentProxy.selectedText ?? "" }   // selected in the app itself
        guard !text.isEmpty else { toast("先点「选择」，再移动光标"); return }
        guard fullAccess else { toast("需要开启「完全访问」"); return }
        sync.copy(text, isSecret: isSecureField)
        if cut, !deleteSelection() { deleteBackward() }
        cancelSelection()
        toast(cut ? "已剪切 \(text.count) 字" : "已复制 \(text.count) 字")
    }

    /// Deletes the chosen text. False if there is none.
    @discardableResult
    private func deleteSelection() -> Bool {
        guard let chosen = selection, !chosen.isEmpty else {
            cancelSelection()
            return false
        }
        cancelSelection()
        if chosen.text == " " {   // 自动排版: none is wanted here
            let line = lineBefore()
            spaces.decline(after: chosen.caretIsInFront ? line : String(line.dropLast()))
        }
        if chosen.caretIsInFront { adjustCursor(utf16Offset: chosen.text.utf16.count) }
        for _ in chosen.characters { deleteBackward() }
        clearedText = chosen.text
        clearedDraft = false
        return true
    }

    private func toast(_ text: String) {
        root?.showToast(text)
    }

    private func pasteSuggestion() {
        guard let text = sync.useSuggestion() else { return }
        if isComposing { commitHighlighted() }
        insertIntoDocument(text)
        updateAutoShift()
    }

    // MARK: actions

    private func handle(_ action: KeyAction) {
        lastKeyTime = CACurrentMediaTime()
        sync.hideSuggestion()
        if action != .space { lastSpaceTap = 0 }
        let had = !nextWords.isEmpty || page == .numbers
        nextWords = []
        if language == .spanish {
            if !performSpanish(action) { perform(action) }
            offerSpanish()
            if had || !nextWords.isEmpty { showCandidates() }
            return
        }
        perform(action)
        if had || page == .numbers, !isComposing, nextWords.isEmpty { showCandidates() }
    }

    private func perform(_ action: KeyAction) {
        switch action {
        case .character(let s): typeCharacter(s)
        case .t9Digit(let d):
            if let ch = d.first, let code = RimeKey.code(for: ch) { sendToRime(code) }
        case .t9Separator:
            if isComposing { sendToRime(0x27) }
            else { insert(typeset("，", .key)) }
        case .backspace:
            if !pendingKeys.isEmpty && !engine.isReady {
                pendingKeys.removeLast()
            } else if isComposing {
                sendToRime(RimeKey.backSpace)
            } else if hasDraft {
                endRun()
                translator.deleteBackward()
            } else {
                if let last = textDocumentProxy.documentContextBeforeInput?.last {
                    deletedThisPress = String(last) + deletedThisPress
                }
                if deleteEmptyPair() { deletedThisPress = "" }
                else if deleteOne() { deletedThisPress = " " + deletedThisPress }
            }
            updateAutoShift()
        case .clearAll: clearAll()
        case .restoreDeleted: restoreDeleted()
        case .space: typeSpace()
        case .returnKey: typeReturn()
        case .shift: tapShift()
        case .page(let p): switchPage(p)
        case .toggleLanguage: use(chinese ? .english : .chinese)
        case .language(let l): use(l)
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
        endRun()
        forgetPairs()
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
            for _ in before { deleteBackward() }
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
        if held != nil {
            held?.append(text)
            return
        }
        if isTranslating {
            if translator.accept(text) { return }
            if translator.hasDraft {   // too long for one translation
                translator.commitOriginal()
                toast("内容太长，已直接输入原文")
            }
        }
        insertIntoDocument(text)
    }

    private func insertIntoDocument(_ typed: String) {
        let (backs, new) = Typeset.settle(typed)
        for _ in 0..<backs {
            var kept = spaces
            _ = kept.deleted()
            delete(1, keeping: kept)
        }
        let text = spaces.take(new)
        guard !text.isEmpty else { return }
        if !openPairs.isEmpty { openPairs[openPairs.count - 1].typed?.append(text) }
        cancelSelection()
        mirror.reset()
        lastSelfEditTime = CACurrentMediaTime()
        preceding.wrote(text, now: lastSelfEditTime)
        if chinese { KeyboardSense.shared.readSoon(preceding.text) }
        latin.typed(text, now: lastSelfEditTime)
        wroteText = true
        if marked.isEmpty {
            edits.run(.plain) { [textDocumentProxy] in textDocumentProxy.insertText(text) }
        } else {   // the word takes the place of its pinyin
            marked = ""
            edits.run(.marked) { [textDocumentProxy] in
                textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
                textDocumentProxy.unmarkText()
            }
        }
        checkReturnKey(now: true)
    }

    /// 自动排版: `text` as it should stand behind `line`, or behind what is in front of the caret now.
    private func typeset(_ text: String, after line: String? = nil, _ kind: Typeset.Kind) -> String {
        guard typesets else { return text }
        let line = line ?? textInFront()
        return Typeset.fit(text, after: line, kind, gap: spaces.wanted(after: line))
    }

    /// While a word is being typed the app may count its pinyin as text, so what was there before counts.
    private func textInFront() -> String {
        isComposing ? preceding.text + Typeset.plain(held ?? "") : lineBefore()
    }

    /// The delete key. An added space goes with the only character behind it, then the result is true;
    /// the space itself, once deleted, does not come back.
    @discardableResult
    private func deleteOne() -> Bool {
        let line = lineBefore()
        var kept = spaces
        var also = kept.deleted()
        if also, line.dropLast().last != " " {   // the caret is not where we thought
            also = false
            kept.forget()
        }
        if !also, line.last == " " { kept.decline(after: String(line.dropLast())) }
        delete(also ? 2 : 1, keeping: kept)
        return also
    }

    /// Deletes in front of the caret and still knows what is there.
    private func delete(_ count: Int, keeping kept: AddedSpaces) {
        var known = preceding
        for _ in 0..<count { deleteBackward() }
        known.deleted(count, now: lastSelfEditTime)
        preceding = known
        spaces = kept
    }

    private func deleteBackward() {
        spaces.forget()
        if let typed = openPairs.last?.typed {
            if typed.isEmpty { openPairs.removeLast() } else { openPairs[openPairs.count - 1].typed?.removeLast() }
        }
        mirror.reset()
        preceding.reset()
        endRun()
        wroteText = false
        lastSelfEditTime = CACurrentMediaTime()
        latin.deleted(now: lastSelfEditTime)
        edits.run(.plain) { [textDocumentProxy] in textDocumentProxy.deleteBackward() }
        checkReturnKey(now: false)
    }

    // MARK: paired symbols

    /// Text that ends with a symbol: 《 also brings 》 and leaves the caret in between, 》 in front of
    /// a 》 steps over it. `（）` as one text does the same. `word` goes in front of it, see `takeWord`.
    private func typeSymbol(_ text: String, after word: String = "") {
        let whole = Pairs.isPair(text)
        guard whole || (settings.input.pairSymbols && chinese && !isSecureField), !hasDraft, !isTranslating,
              let symbol = whole ? text.first : text.last else {
            insert(word + text)
            return
        }
        let around = textAround()
        let edit = whole ? Pairs.close(of: symbol).map(Pairs.Edit.pair) ?? .plain
            : Pairs.plan(symbol, before: around.before + word, after: around.after)
        switch edit {
        case .plain:
            insertIntoDocument(word + text)
        case .step:
            insertIntoDocument(word)
            let kept = openPairs   // still known: the caret moves by what we typed
            adjustCursor(utf16Offset: 1)
            openPairs = kept
            if let inner = openPairs.last, inner.close == symbol {
                openPairs.removeLast()
                if !openPairs.isEmpty {
                    openPairs[openPairs.count - 1].typed = inner.typed.flatMap { typed in
                        openPairs[openPairs.count - 1].typed.map { $0 + String(inner.open) + typed + String(inner.close) }
                    }
                }
            } else {
                forgetPairs()
            }
            mirror.reset()
        case .pair(let close):
            var outer = openPairs
            if !outer.isEmpty { outer[outer.count - 1].typed?.append(word) }
            insertIntoDocument(word + (whole ? text : text + String(close)))
            adjustCursor(utf16Offset: -1)
            mirror.reset()
            openPairs = outer.suffix(15) + [OpenPair(open: symbol, close: close, typed: "")]
        }
    }

    /// The text around the caret, from what we typed ourselves when that is certain.
    private func textAround() -> (before: String, after: String) {
        let before = textDocumentProxy.documentContextBeforeInput ?? "", after = textDocumentProxy.documentContextAfterInput ?? ""
        // Apps report the caret late, but not later than somebody can tap elsewhere.
        if let last = openPairs.last, let typed = last.typed,
           CACurrentMediaTime() - lastSelfEditTime < 0.35 || (before.isEmpty && after.isEmpty) {
            return (String(last.open) + typed, String(last.close))
        }
        return (before, after)
    }

    /// Delete in an empty pair that we typed takes both halves; behind it, only the closing one.
    private func deleteEmptyPair() -> Bool {
        guard let last = openPairs.last else { return false }
        let around = textAround()
        guard around.after.first == last.close, Pairs.isEmpty(before: around.before, after: around.after) else {
            if around.after.first != last.close { forgetPairs() }   // the caret left it: an ordinary delete
            return false
        }
        let outer = Array(openPairs.dropLast())
        openPairs = []
        adjustCursor(utf16Offset: 1)
        deleteBackward()
        deleteBackward()
        openPairs = outer
        return true
    }

    private func forgetPairs() {
        openPairs = []
        spaces.forget()
    }

    // MARK: settings

    /// Opens the app. A keyboard has no call of its own for that; its application object, at the end
    /// of the responder chain, has one.
    private func openApp(_ page: String = "settings") {
        guard let url = URL(string: "ayime://\(page)") else { return }
        var responder: UIResponder? = self
        while let next = responder {
            if let application = next as? UIApplication {
                application.open(url, options: [:]) { [weak self] opened in
                    if !opened { self?.settingsNotOpened() }
                }
                return
            }
            responder = next.next
        }
        settingsNotOpened()
    }

    private func settingsNotOpened() {
        toast(fullAccess ? "请从主屏幕打开「月影输入法」" : "开启「完全访问」后，才能从这里打开设置")
    }

    /// 拼音显示在输入框: keeps the pinyin in the text field the same as the composition.
    private func updateMarkedText() {
        guard held == nil else { return }   // the pinyin is replaced in a moment
        let text = isComposing && !showsPinyinInBar && !isSecureField ? snapshot.preedit : ""
        guard text != marked || (!text.isEmpty && snapshot.caret != markedCaret) else { return }
        mirror.reset()
        lastSelfEditTime = CACurrentMediaTime()
        marked = text
        markedCaret = snapshot.caret
        let caret = text.isEmpty ? 0 : markedCaret
        edits.run(.marked) { [textDocumentProxy] in
            textDocumentProxy.setMarkedText(text, selectedRange: NSRange(location: caret, length: 0))
            if text.isEmpty { textDocumentProxy.unmarkText() }
        }
    }

    // MARK: looking ahead

    /// How unlikely each letter is now, for the touch areas of the keys.
    private func letterCosts() -> [Double]? {
        guard settings.keyboard.smartKeys, page == .letters, !isSecureField, let model = Prediction.letters else { return nil }
        if chinese {
            guard layoutKind == .qwerty else { return nil }
            let waiting = pendingKeys.compactMap { pending -> Character? in
                guard case .key(let code) = pending else { return nil }
                return Unicode.Scalar(UInt32(bitPattern: code)).map(Character.init)
            }
            let typed = snapshot.input + String(waiting)
            // Behind i (isj) and u (umumu) pinyin begins anew.
            return model.costs(after: typed.first == "i" || typed.first == "u" ? String(typed.dropFirst()) : typed, .pinyin)
        }
        switch textDocumentProxy.keyboardType ?? .default {
        case .default, .twitter, .webSearch, .namePhonePad: break
        default: return nil   // addresses and codes follow no language
        }
        if language == .spanish, let model = Prediction.spanishLetters {
            return model.costs(after: String(decoding: LatinWords.fold(spanishTyping.word) ?? [], as: UTF8.self), .words)
        }
        let before = hasDraft ? translator.draft : textDocumentProxy.documentContextBeforeInput ?? ""
        return model.costs(after: String(before.reversed().prefix { $0.isASCII && $0.isLetter }.reversed()), .words)
    }

    /// A Chinese word was typed: remember what it followed and offer what may come next.
    private func committed(_ text: String) {
        cloud.changed()
        nextWords = []
        guard settings.input.nextWords, chinese, !isSecureField else { return }
        if hasAccess, WordHistory.isWord(text), !lastWord.isEmpty {
            history.learn(text, after: lastWord, now: Date().timeIntervalSince1970)
            unsavedWords += 1
            if unsavedWords >= 20 { saveHistory() }
        }
        let end = String(text.reversed().prefix { WordHistory.isWord(String($0)) }.reversed())
        run = String((end.count == text.count ? run + end : end).suffix(WordHistory.maxLength))
        lastWord = WordHistory.isWord(text) ? text : ""
        guard !run.isEmpty else { return }
        // The table is in simplified characters, and so is the model.
        let offered = settings.input.traditional ? [] : Prediction.words?.after(run) ?? []
        nextWords = suggestions(offered, after: text)
        guard settings.input.sense, !settings.input.traditional else { return }
        // The model has read more than the last word. It answers a moment later, long before anybody
        // has looked at the bar.
        let known = hasDraft ? translator.draft : preceding.text
        let shown = nextWords
        KeyboardSense.shared.next(after: known.hasSuffix(text) ? known : known + text) { [weak self] words in
            guard let self, !self.isComposing, self.nextWords == shown, self.lastWord == text else { return }
            self.nextWords = self.suggestions(NextWords.merge(model: words, table: offered), after: text)
            self.showCandidates()
        }
    }

    /// What the user typed here before, then the likely words, and faces for a mood.
    private func suggestions(_ offered: [String], after text: String) -> [String] {
        var words = history.words(after: lastWord)
        for word in offered + history.words(after: lastWord, rest: true) where !words.contains(word) {
            words.append(word)
        }
        words = Array(words.prefix(16))
        if settings.input.faces, let faces = Prediction.faces?.after(text), !faces.isEmpty {
            words.insert(contentsOf: faces, at: min(2, words.count))
        }
        return words
    }

    // MARK: Spanish

    /// Letters go into the text at once; the bar offers whole words for them.
    private var spanishTyping: LatinTyping {
        guard hasDraft else { return latin }
        var draft = LatinTyping()
        draft.told(translator.draft, now: 0)
        return draft
    }

    private func hearText() {
        latin.told(textDocumentProxy.documentContextBeforeInput, now: CACurrentMediaTime())
    }

    private func offerSpanish() {
        nextWords = []
        latinReplaces = false
        guard language == .spanish, page == .letters, !isSecureField, let words = Prediction.spanish else { return }
        switch textDocumentProxy.keyboardType ?? .default {
        case .emailAddress, .URL, .asciiCapable: return
        default: break
        }
        // In the middle of a word its beginning would be replaced and the rest stay.
        if !hasDraft, let next = textDocumentProxy.documentContextAfterInput?.first, LatinWords.isLetter(next) { return }
        let typing = spanishTyping
        guard !typing.word.isEmpty else {
            if settings.input.nextWords, typing.line.last == " " { nextWords = words.follow(typing.line) }
            return
        }
        let offer = words.offer(for: typing.word, after: typing.front)
        latinReplaces = offer.replaces && !latinKept.contains(typing.word.lowercased())
        nextWords = offer.items
        if offer.replaces, !latinReplaces, nextWords.count > 1 { nextWords.swapAt(0, 1) }
    }

    /// Keys that mean more behind a Spanish word. False: the key does what it always does.
    private func performSpanish(_ action: KeyAction) -> Bool {
        let undo = latinUndo, spaced = latinSpace
        latinUndo = nil
        latinSpace = false
        let typing = spanishTyping
        switch action {
        case .space:
            offerSpanish()
            guard latinReplaces, let word = nextWords.first else { return false }
            nextWords = []
            replace(typing.word, with: word + " ")
            latinUndo = (typing.word, word + " ")
            lastSpaceTap = CACurrentMediaTime()
        case .character(let s) where s.count == 1 && ".,;:!?)»".contains(s):
            if spaced, typing.line.last == " " {   // "hola " and a comma: "hola,"
                replace(" ", with: s)
            } else {
                offerSpanish()
                guard latinReplaces, let word = nextWords.first else { return false }
                nextWords = []
                replace(typing.word, with: word + s)
                latinUndo = (typing.word + s, word + s)
            }
        case .backspace:   // right after a correction: what was typed is meant
            guard let undo, typing.line.hasSuffix(undo.written) else { return false }
            replace(undo.written, with: undo.typed)
            latinKept.insert(undo.typed.lowercased().filter(LatinWords.isLetter))
        default: return false
        }
        updateAutoShift()
        return true
    }

    private func chooseSpanish(_ word: String) {
        let typing = spanishTyping
        if word == typing.word { latinKept.insert(word.lowercased()) }
        nextWords = []
        replace(typing.word, with: word + " ")
        latinUndo = nil
        latinSpace = true
        lastSpaceTap = 0
        if shift == .on { shift = .off; shiftIsAuto = false }
        updateAutoShift()
        refreshLayout()
        offerSpanish()
        showCandidates()
    }

    /// Writes `new` in place of `old`, the text right in front of the caret.
    private func replace(_ old: String, with new: String) {
        let same = zip(old, new).prefix { $0 == $1 }.count
        for _ in 0..<(old.count - same) {
            if hasDraft { translator.deleteBackward() } else { deleteBackward() }
        }
        insert(String(new.dropFirst(same)))
    }

    private func typeNextWord(_ word: String) {
        lastKeyTime = CACurrentMediaTime()
        if language == .spanish { return chooseSpanish(word) }
        insert(typeset(word, .word))
        committed(word)
        showCandidates()
    }

    /// Something else than a Chinese word was typed: what comes now does not follow on the last one.
    private func endRun() {
        run = ""
        lastWord = ""
        guard !nextWords.isEmpty else { return }
        nextWords = []
        if !isComposing { showCandidates() }
    }

    private func loadHistory() {
        historyLoaded = true
        unsavedWords = 0
        history = settings.input.nextWords ? WordHistory.load(AppGroup.nextWordsURL) : WordHistory()
        if !settings.input.nextWords { endRun() }
    }

    private func saveHistory() {
        guard hasAccess, historyLoaded, unsavedWords > 0, settings.input.nextWords else { return }
        unsavedWords = 0
        history.save(AppGroup.nextWordsURL)
    }

    private func showCandidates() {
        root?.update(snapshot: snapshot, nextWords: nextWords, symbols: symbolRow(),
                     highlighted: language == .spanish && latinReplaces ? 0 : -1)
    }

    /// Punctuation above the number keypad, the likely ones first.
    private func symbolRow() -> [String] {
        guard page == .numbers, !symbolRowClosed, !isComposing, !isSecureField, selection == nil, sync.suggestion == nil,
              bannerMessage() == nil, root?.isEditing != true else { return [] }
        let before = hasDraft ? translator.draft : textAround().before
        return SymbolGuess.row(before: before, chinese: chinese, pairs: settings.input.pairSymbols && !isTranslating)
    }

    /// v and a calculation: digits and signs go on with it, from whichever page.
    private var isCalculating: Bool { chinese && !isSecureField && !isT9 && isComposing && ModeKeys.isOpen(snapshot.input) }

    private func typeCharacter(_ s: String) {
        let useChinese = chinese && !isSecureField
        if isCalculating, let key = ModeKeys.key(for: s, after: snapshot.input), let code = RimeKey.code(for: key) {
            sendToRime(code, fallbackInsert: false)
            return
        }
        if useChinese, page == .letters, s.count == 1, let ch = s.first, ch.isASCII, ch.isLetter {
            if shift != .off {   // capitals are text: after the word that is being typed, no candidates
                if waits(for: .text(s.uppercased())) { consumeShift(); return }
                typeBehindWord(s.uppercased())
                consumeShift()
                return
            }
            if let code = RimeKey.code(for: ch) {
                if engine.isReady { sendToRime(code); return }
                if engine.status == .loading { pendingKeys.append(.key(code)); return }
            }
            endRun()
            insert(typeset(s, .raw))   // Rime unavailable: still let the user type
            return
        }

        if useChinese, waits(for: .text(s)) { return }
        var text = s
        if !useChinese, page == .letters, shift != .off { text = s.uppercased() }
        typeBehindWord(text)
        consumeShift()
        updateAutoShift()
    }

    /// A number, a symbol or a capital: ends the word that is being typed and comes behind it.
    private func typeBehindWord(_ text: String) {
        let line = textInFront()
        let word = chinese && !isSecureField ? takeWord() : ""
        endRun()
        typeSymbol(typeset(text, after: line + Typeset.plain(word), chinese ? .key : .raw), after: word)
        // Behind a number: its unit, by what the number is about.
        guard page == .letters, settings.input.nextWords, chinese, !isSecureField, text.last?.isNumber == true else { return }
        nextWords = UnitGuess.after(lineBefore())
        if !nextWords.isEmpty { showCandidates() }
    }

    /// The text in front of the caret as far as the keyboard knows, also right after typing.
    private func lineBefore() -> String {
        preceding.line(told: hasDraft ? translator.draft : textDocumentProxy.documentContextBeforeInput, now: CACurrentMediaTime())
    }

    /// The engine is not ready and letters wait for it: what is typed behind them has to wait, too.
    private func waits(for next: Pending) -> Bool {
        guard !pendingKeys.isEmpty, engine.status == .loading else { return false }
        pendingKeys.append(next)
        return true
    }

    private func typeSpace() {
        let useChinese = chinese && !isSecureField
        if useChinese, waits(for: .space) { return }
        if useChinese && isComposing {
            if settings.input.spaceSelectsFirst {
                sendToRime(RimeKey.space, fallbackInsert: false)
            } else {
                insertRawInput()
            }
            return
        }
        endRun()
        if hasDraft {
            insert(" ")
            updateAutoShift()
            return
        }
        let now = CACurrentMediaTime()
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if !useChinese, !isSecureField, now - lastSpaceTap < 0.4, before.hasSuffix(" "),
           let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
            deleteBackward()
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
            if isT9 || (isCalculating && snapshot.input.count > 1) {
                commitHighlighted()
            } else {
                insertRawInput()
            }
            return
        }
        endRun()
        forgetPairs()
        if hasDraft {
            translator.commit()
        } else {
            insertIntoDocument("\n")
            wroteText = false   // it may have been sent
            checkReturnKey(now: false)
        }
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
        var before = hasDraft ? translator.draft : textDocumentProxy.documentContextBeforeInput ?? ""
        if language == .spanish {
            before = spanishTyping.line
            if before.hasSuffix("¿") || before.hasSuffix("¡") { before.removeLast() }   // ¿Qué …
        }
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
        if p != .letters && chinese && isComposing && !isCalculating { commitHighlighted() }
        if p == .symbols && page != .symbols { symbolsReturn = page }
        if p != page { symbolRowClosed = false }
        page = p
        if p == .letters { updateAutoShift() }
        refreshLayout()
    }

    /// A tap on the language key goes from Chinese to English and from anything else back to Chinese.
    private func use(_ new: Language) {
        guard new != language || isSecureField else { return }
        guard !isSecureField else {
            toast("密码框仅支持英文输入")
            return
        }
        pendingKeys.removeAll()
        if isComposing {
            if isT9 {
                commitHighlighted()
            } else {
                insertRawInput()
            }
        }
        language = new
        preferredLanguage = new
        page = .letters
        shift = .off
        shiftIsAuto = false
        endRun()
        if new == .spanish { hearText() }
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
            if engine.status == .loading { pendingKeys.append(.key(code)) }
            return
        }
        if !isComposing, (0x21..<0x7f).contains(code) {   // a word begins
            let line = lineBefore()
            engine.follow(on: preceding.begin(told: line, now: CACurrentMediaTime()), line: line)
        }
        let handled = engine.process(code, mask: mask)
        if let commit = engine.takeCommit() {
            insert(typeset(commit, .word))
            committed(commit)
        }
        if !handled && fallbackInsert {
            switch code {
            case RimeKey.returnKey: insertIntoDocument("\n")
            case RimeKey.backSpace: deleteBackward()
            case 0x20..<0x7f:
                if let scalar = Unicode.Scalar(UInt32(code)) { insert(String(Character(scalar))) }
            default: break
            }
        }
        refreshSnapshot()
    }

    /// Types the letters themselves instead of a word.
    private func insertRawInput() {
        let raw = snapshot.input
        engine.clear()
        insert(typeset(raw, .word))
        endRun()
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
                insertRawInput()
                return
            }
            let beforeInput = snapshot.input
            selectCandidate(target.index)
            if isComposing && snapshot.input == beforeInput { break }
        }
    }

    /// Ends the composition with its first word like `commitHighlighted`, but gives the word back: a
    /// number or symbol typed behind it goes into the text together with it. Two edits, the first in
    /// place of the pinyin in the text field, could reach the app in the wrong order.
    private func takeWord() -> String {
        guard isComposing else { return "" }
        held = ""
        commitHighlighted()
        if isComposing { insertRawInput() }
        let word = held ?? ""
        held = nil
        if word.isEmpty { updateMarkedText() }
        return word
    }

    private func candidateTapped(_ index: Int) {
        lastKeyTime = CACurrentMediaTime()
        selectCandidate(index)
    }

    private func selectCandidate(_ index: Int) {
        engine.selectCandidate(index)
        if let commit = engine.takeCommit() {
            insert(typeset(commit, .word))
            committed(commit)
        }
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
        showCandidates()
    }

    private func sideListSelected(_ index: Int) {
        guard index < sideItems.count else { return }
        feedback.keyDown(KeyModel(action: .none))
        let item = sideItems[index]
        if isComposing, page == .letters {
            if let input = T9Pinyin.apply(item, to: snapshot.input) {
                engine.setInput(input)
                refreshSnapshot()
            }
        } else if isCalculating {
            typeCharacter(item)
        } else {
            endRun()
            typeSymbol(typeset(item, .key))
            showCandidates()
        }
    }

    /// The engine is with another keyboard, and so is the text field.
    private func forgetWord() {
        guard isComposing else { return }
        snapshot = RimeSnapshot()
        marked = ""
        translator.isComposing = false
        showCandidates()
    }

    private func refreshSnapshot() {
        let wasComposing = isComposing
        snapshot = engine.snapshot()
        updateMarkedText()
        showCandidates()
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

/// iOS sends marked text (the pinyin in the text field) and ordinary edits to the app in two ways.
/// Of one moment they can arrive in either order, so the second kind waits until the first is out.
@MainActor
private final class EditOrder {
    enum Kind { case marked, plain }
    private var waiting: [(kind: Kind, edit: () -> Void)] = []
    private var last: Kind?
    private var round = 0

    func run(_ kind: Kind, _ edit: @escaping () -> Void) {
        guard waiting.isEmpty, last == nil || last == kind else { return waiting.append((kind, edit)) }
        perform(kind, edit)
    }

    /// The keyboard goes away: nothing may be lost.
    func finish() {
        let rest = waiting
        waiting = []
        rest.forEach { $0.edit() }
    }

    private func perform(_ kind: Kind, _ edit: () -> Void) {
        last = kind
        edit()
        round += 1
        let mine = round
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.round == mine else { return }
                self.last = nil
                while let next = self.waiting.first, self.last == nil || self.last == next.kind {
                    self.waiting.removeFirst()
                    self.perform(next.kind, next.edit)
                }
            }
        }
    }
}
