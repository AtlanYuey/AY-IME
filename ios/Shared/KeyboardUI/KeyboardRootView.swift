import UIKit

/// Candidate bar + keys + expanded candidate panel. Shared by the keyboard
/// extension and the live preview in the app.
final class KeyboardRootView: UIView {
    static let barHeight: CGFloat = 50

    let bar: CandidateBar
    let keys: KeysView
    let panel: CandidatePanel
    private(set) var style: KeyboardStyle
    private(set) var isExpanded = false

    init(style: KeyboardStyle, layout: KeyboardLayout) {
        self.style = style
        bar = CandidateBar(style: style)
        keys = KeysView(layout: layout, style: style)
        panel = CandidatePanel(style: style)
        super.init(frame: .zero)
        backgroundColor = .clear
        addSubview(bar)
        addSubview(keys)
        panel.headerHeight = Self.barHeight
        panel.isHidden = true
        panel.alpha = 0
        addSubview(panel)
        bar.onExpand = { [weak self] in self?.setExpanded(true, animated: true) }
        panel.onCollapse = { [weak self] in self?.setExpanded(false, animated: true) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func preferredHeight(isLandscape: Bool) -> CGFloat {
        Self.barHeight + style.keysHeight(isLandscape: isLandscape)
    }

    func update(style: KeyboardStyle, layout: KeyboardLayout, showPinyin: Bool) {
        self.style = style
        bar.update(style: style, showPinyin: showPinyin)
        keys.update(layout: layout, style: style)
        panel.update(style: style)
        setNeedsLayout()
    }

    func update(snapshot: RimeSnapshot) {
        bar.update(snapshot: snapshot)
        if isExpanded {
            if snapshot.isComposing { panel.update(snapshot: snapshot) }
            else { setExpanded(false, animated: true) }
        } else {
            panel.update(snapshot: snapshot)
        }
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        if expanded {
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

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        bar.frame = CGRect(x: 0, y: 0, width: b.width, height: Self.barHeight)
        keys.frame = CGRect(x: 0, y: Self.barHeight, width: b.width, height: max(0, b.height - Self.barHeight))
        panel.bounds = b
        panel.center = CGPoint(x: b.midX, y: b.midY)
    }
}
