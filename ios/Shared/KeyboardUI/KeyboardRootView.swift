import UIKit

/// Candidate bar + keys + expanded candidate panel. Shared by the keyboard
/// extension and the live preview in the app.
final class KeyboardRootView: UIView {
    let bar: CandidateBar
    let keys: KeysView
    let panel: CandidatePanel
    let clipboard: ClipboardPanel
    let edit: EditPanel
    private(set) var style: KeyboardStyle
    private var showPinyin = true
    private var lastSnapshot = RimeSnapshot()
    private(set) var isExpanded = false
    private(set) var isClipboardOpen = false
    private(set) var isEditing = false
    private let toast = UILabel()
    private var toastToken = 0

    var barHeight: CGFloat {
        CandidateBar.preferredHeight(style: style, showPinyin: showPinyin)
    }

    init(style: KeyboardStyle, layout: KeyboardLayout) {
        self.style = style
        bar = CandidateBar(style: style)
        keys = KeysView(layout: layout, style: style)
        panel = CandidatePanel(style: style)
        clipboard = ClipboardPanel(style: style)
        edit = EditPanel(style: style)
        super.init(frame: .zero)
        backgroundColor = .clear
        overrideUserInterfaceStyle = style.isDark ? .dark : .light
        addSubview(bar)
        addSubview(keys)
        edit.isHidden = true
        edit.alpha = 0
        addSubview(edit)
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
        panel.onCollapse = { [weak self] in self?.setExpanded(false, animated: true) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func preferredHeight(isLandscape: Bool, isPad: Bool = false) -> CGFloat {
        barHeight + style.keysHeight(isLandscape: isLandscape, isPad: isPad)
    }

    func update(style: KeyboardStyle, layout: KeyboardLayout, showPinyin: Bool) {
        self.style = style
        self.showPinyin = showPinyin
        overrideUserInterfaceStyle = style.isDark ? .dark : .light
        panel.headerHeight = barHeight
        clipboard.headerHeight = barHeight
        bar.update(style: style, showPinyin: showPinyin)
        keys.update(layout: layout, style: style)
        panel.update(style: style)
        clipboard.update(style: style)
        edit.update(style: style)
        setNeedsLayout()
    }

    func update(snapshot: RimeSnapshot) {
        lastSnapshot = snapshot
        bar.update(snapshot: snapshot)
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
        toast.frame = CGRect(x: (bounds.width - width) / 2, y: barHeight + 10, width: width, height: 32)
        toast.layer.cornerRadius = 16
    }

    /// The editing panel takes the place of the keys; the toolbar stays.
    func setEditing(_ editing: Bool, animated: Bool) {
        guard editing != isEditing else { return }
        isEditing = editing
        if editing {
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

    func setClipboardOpen(_ open: Bool, animated: Bool) {
        guard open != isClipboardOpen else { return }
        isClipboardOpen = open
        if open {
            if isExpanded { setExpanded(false, animated: false) }
            if isEditing { setEditing(false, animated: false) }
            clipboard.isHidden = false
            clipboard.transform = CGAffineTransform(translationX: 0, y: 12)
        }
        let changes = {
            self.clipboard.alpha = open ? 1 : 0
            self.clipboard.transform = open ? .identity : CGAffineTransform(translationX: 0, y: 12)
            self.keys.alpha = open ? 0 : 1
            self.bar.alpha = open ? 0 : 1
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
        let b = bounds
        let h = barHeight
        bar.frame = CGRect(x: 0, y: 0, width: b.width, height: h)
        keys.frame = CGRect(x: 0, y: h, width: b.width, height: max(0, b.height - h))
        edit.bounds = CGRect(origin: .zero, size: keys.frame.size)
        edit.center = CGPoint(x: keys.frame.midX, y: keys.frame.midY)
        panel.bounds = b
        panel.center = CGPoint(x: b.midX, y: b.midY)
        clipboard.bounds = b
        clipboard.center = CGPoint(x: b.midX, y: b.midY)
        if toast.alpha > 0 { positionToast() }
    }
}
