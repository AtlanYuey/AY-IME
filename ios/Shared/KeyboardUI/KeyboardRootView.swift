import UIKit

/// Candidate bar + keys + expanded candidate panel. Shared by the keyboard
/// extension and the live preview in the app.
final class KeyboardRootView: UIView {
    let bar: CandidateBar
    let keys: KeysView
    let panel: CandidatePanel
    let clipboard: ClipboardPanel
    let edit: EditPanel
    let strip: TranslateStrip
    let choices: TranslateChoices
    private(set) var style: KeyboardStyle
    private var showPinyin = true
    private var lastSnapshot = RimeSnapshot()
    private(set) var isExpanded = false
    private(set) var isClipboardOpen = false
    private(set) var isEditing = false
    private(set) var isTranslating = false
    private(set) var isChoosing = false
    private var isCompact = false
    private let toast = UILabel()
    private var toastToken = 0

    private let ground = KeyboardGround()

    /// Whether the colours are still the right ones.
    func fits(_ new: KeyboardStyle) -> Bool { new.isDark == style.isDark && new.needsOwnGround == style.needsOwnGround }
    var barHeight: CGFloat {
        CandidateBar.preferredHeight(style: style, showPinyin: showPinyin)
    }
    /// The translation strip sits above everything else.
    private var stripHeight: CGFloat { isTranslating ? TranslateStrip.height(isLandscape: isCompact) : 0 }

    /// The two large panels lie on the bare background of the keyboard, with nothing under them.
    private var stripAlpha: CGFloat { isTranslating && !isExpanded && !isClipboardOpen ? 1 : 0 }

    init(style: KeyboardStyle, layout: KeyboardLayout) {
        self.style = style
        bar = CandidateBar(style: style)
        keys = KeysView(layout: layout, style: style)
        panel = CandidatePanel(style: style)
        clipboard = ClipboardPanel(style: style)
        edit = EditPanel(style: style)
        strip = TranslateStrip(style: style)
        choices = TranslateChoices(style: style)
        super.init(frame: .zero)
        backgroundColor = style.ground
        overrideUserInterfaceStyle = style.isDark ? .dark : .light
        ground.update(style: style)
        addSubview(ground)
        addSubview(bar)
        addSubview(keys)
        edit.isHidden = true
        edit.alpha = 0
        addSubview(edit)
        for v in [strip, choices] {
            v.isHidden = true
            v.alpha = 0
            addSubview(v)
        }
        panel.headerHeight = barHeight
        panel.isHidden = true
        panel.alpha = 0
        addSubview(panel)
        clipboard.headerHeight = barHeight
        clipboard.isHidden = true
        clipboard.alpha = 0
        addSubview(clipboard)
        clipboard.onClose = { [weak self] in self?.setClipboardOpen(false, animated: true) }
        toast.font = .systemFont(ofSize: 13, weight: .medium)
        toast.textAlignment = .center
        toast.textColor = .white
        toast.backgroundColor = UIColor(white: 0.1, alpha: 0.86)
        toast.layer.cornerCurve = .continuous
        toast.layer.masksToBounds = true
        toast.alpha = 0
        toast.isUserInteractionEnabled = false
        addSubview(toast)
        bar.onExpand = { [weak self] in self?.setExpanded(true, animated: true) }
        // Two fingers at once: the one that landed first counts first.
        bar.onTouch = { [weak self] in self?.keys.commitWaiting() }
        keys.onTouch = { [weak self] in self?.bar.finishTap() }
        panel.onCollapse = { [weak self] in self?.setExpanded(false, animated: true) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Fingers that mean the first row of keys often land a little above it, in the bar.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        let above = keys.frame.minY - point.y
        guard above > 0, above < 20, keys.alpha > 0.01, hit.isDescendant(of: bar) else { return hit }
        return Tap.reachesKeys(above: above, free: bar.isFree(at: convert(point, to: bar)), typing: keys.isTyping,
                               candidates: bar.showsCandidates) ? keys : hit
    }

    func preferredHeight(isLandscape: Bool, isPad: Bool = false) -> CGFloat {
        if isCompact != isLandscape {
            isCompact = isLandscape
            setNeedsLayout()
        }
        wantedHeight = stripHeight + barHeight + style.keysHeight(isLandscape: isLandscape, isPad: isPad)
        return wantedHeight
    }
    private var wantedHeight: CGFloat = 0
    /// Until iOS has given a new keyboard its height, it is as high as the screen: the first row of keys
    /// would fill the keyboard and the others lie below it.
    private var space: CGRect {
        guard wantedHeight > 0, bounds.height > wantedHeight * 1.6 else { return bounds }
        return CGRect(x: 0, y: 0, width: bounds.width, height: wantedHeight)
    }

    func update(style: KeyboardStyle, layout: KeyboardLayout, showPinyin: Bool) {
        self.style = style
        self.showPinyin = showPinyin
        backgroundColor = style.ground
        overrideUserInterfaceStyle = style.isDark ? .dark : .light
        ground.update(style: style)
        panel.headerHeight = barHeight
        clipboard.headerHeight = barHeight
        bar.update(style: style, showPinyin: showPinyin)
        keys.update(layout: layout, style: style)
        panel.update(style: style)
        panel.showPinyin = showPinyin
        clipboard.update(style: style)
        edit.update(style: style)
        strip.update(style: style)
        choices.update(style: style)
        setNeedsLayout()
    }

    /// `nextWords`: what may follow the word just typed, `symbols`: punctuation instead of it;
    /// shown while nothing is being composed.
    func update(snapshot: RimeSnapshot, nextWords: [String] = [], symbols: [String] = [], highlighted: Int = -1) {
        lastSnapshot = snapshot
        bar.update(snapshot: snapshot, nextWords: nextWords, symbols: symbols, highlighted: highlighted)
        if isExpanded {
            if snapshot.isComposing { panel.update(snapshot: snapshot) }
            else { setExpanded(false, animated: true) }
        }
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        if expanded {
            panel.update(snapshot: lastSnapshot)
            panel.isHidden = false
            panel.transform = CGAffineTransform(translationX: 0, y: -10)
        }
        let changes = {
            self.panel.alpha = expanded ? 1 : 0
            self.panel.transform = expanded ? .identity : CGAffineTransform(translationX: 0, y: -10)
            self.keys.alpha = expanded ? 0 : 1
            self.bar.alpha = expanded ? 0 : 1
            self.strip.alpha = self.stripAlpha
        }
        let done: (Bool) -> Void = { _ in
            if !self.isExpanded { self.panel.isHidden = true; self.panel.transform = .identity }
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: done)
        } else {
            changes()
            done(true)
        }
    }

    /// A short message floating over the keys.
    func showToast(_ text: String) {
        bringSubviewToFront(toast)
        toast.text = text
        positionToast()
        toastToken += 1
        let token = toastToken
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard let self, self.toastToken == token else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }

    private func positionToast() {
        let width = max(0, min(bounds.width - 40, toast.intrinsicContentSize.width + 30))
        toast.frame = CGRect(x: (bounds.width - width) / 2, y: stripHeight + barHeight + 10, width: width, height: 32)
        toast.layer.cornerRadius = 16
    }

    /// The editing panel takes the place of the keys; the toolbar stays.
    func setEditing(_ editing: Bool, animated: Bool) {
        guard editing != isEditing else { return }
        isEditing = editing
        if editing {
            if isChoosing { setChoosing(false, animated: false) }
            if isExpanded { setExpanded(false, animated: false) }
            if isClipboardOpen { setClipboardOpen(false, animated: false) }
            edit.isHidden = false
            edit.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
        }
        let changes = {
            self.edit.alpha = editing ? 1 : 0
            self.edit.transform = editing ? .identity : CGAffineTransform(scaleX: 0.97, y: 0.97)
            self.keys.alpha = editing ? 0 : 1
        }
        let done: (Bool) -> Void = { _ in
            if !self.isEditing { self.edit.isHidden = true; self.edit.transform = .identity }
        }
        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: done)
        } else {
            changes()
            done(true)
        }
    }

    /// Shows the translation strip. The keyboard grows by its height, see `preferredHeight`.
    func setTranslating(_ on: Bool, animated: Bool) {
        guard on != isTranslating else { return }
        isTranslating = on
        if on { strip.isHidden = false } else if isChoosing { setChoosing(false, animated: animated) }
        setNeedsLayout()
        let changes = { self.strip.alpha = self.stripAlpha }
        let done: (Bool) -> Void = { _ in if !self.isTranslating { self.strip.isHidden = true } }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes, completion: done)
        } else {
            changes()
            done(true)
        }
    }

    /// The languages and services to translate with take the place of the keys.
    func setChoosing(_ choosing: Bool, animated: Bool) {
        guard choosing != isChoosing else { return }
        isChoosing = choosing
        if choosing {
            if isExpanded { setExpanded(false, animated: false) }
            if isClipboardOpen { setClipboardOpen(false, animated: false) }
            if isEditing { setEditing(false, animated: false) }
            choices.scrollToTop()
            choices.isHidden = false
        }
        let changes = {
            self.choices.alpha = choosing ? 1 : 0
            self.keys.alpha = choosing ? 0 : 1
        }
        let done: (Bool) -> Void = { _ in if !self.isChoosing { self.choices.isHidden = true } }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes, completion: done)
        } else {
            changes()
            done(true)
        }
    }

    func setClipboardOpen(_ open: Bool, animated: Bool) {
        guard open != isClipboardOpen else { return }
        isClipboardOpen = open
        if open {
            if isExpanded { setExpanded(false, animated: false) }
            if isEditing { setEditing(false, animated: false) }
            if isChoosing { setChoosing(false, animated: false) }
            clipboard.isHidden = false
            clipboard.transform = CGAffineTransform(translationX: 0, y: 12)
        }
        let changes = {
            self.clipboard.alpha = open ? 1 : 0
            self.clipboard.transform = open ? .identity : CGAffineTransform(translationX: 0, y: 12)
            self.keys.alpha = open ? 0 : 1
            self.bar.alpha = open ? 0 : 1
            self.strip.alpha = self.stripAlpha
        }
        let done: (Bool) -> Void = { _ in
            if !self.isClipboardOpen { self.clipboard.isHidden = true; self.clipboard.transform = .identity }
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: done)
        } else {
            changes()
            done(true)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = space
        let h = barHeight
        let top = stripHeight
        ground.frame = b
        strip.frame = CGRect(x: 0, y: 0, width: b.width, height: TranslateStrip.height(isLandscape: isCompact))
        bar.frame = CGRect(x: 0, y: top, width: b.width, height: h)
        keys.frame = CGRect(x: 0, y: top + h, width: b.width, height: max(0, b.height - top - h))
        choices.frame = keys.frame
        edit.bounds = CGRect(origin: .zero, size: keys.frame.size)
        edit.center = CGPoint(x: keys.frame.midX, y: keys.frame.midY)
        panel.bounds = b
        panel.center = CGPoint(x: b.midX, y: b.midY)
        clipboard.bounds = b
        clipboard.center = CGPoint(x: b.midX, y: b.midY)
        if toast.alpha > 0 { positionToast() }
    }
}
