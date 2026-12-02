import UIKit

/// Lays out the keys of a `KeyboardLayout` and turns touches into `KeyAction`s.
///
/// Behaviour follows the system keyboard: a key fires on touch-up, a new touch
/// commits the previous one immediately (fast two-thumb typing), the finger may
/// slide onto a neighbouring key, delete repeats while held (with a tick of
/// feedback for every character), a swipe up or down on keys with an alternate
/// character types that character, swiping up on delete clears everything before
/// the cursor and swiping down brings it back, and dragging the space bar moves
/// the cursor.
final class KeysView: UIView {
    var onAction: ((KeyAction) -> Void)?
    var onKeyDown: ((KeyModel) -> Void)?           // feedback: every press and repeat
    var onPress: ((KeyModel) -> Void)?             // a finger lands on a key
    var onGlobe: ((UIView, UIEvent?) -> Void)?
    var onCursorMove: ((Int) -> Void)?
    var onSideListSelect: ((Int) -> Void)?

    var calloutsEnabled = true
    var cursorDragEnabled = true

    private(set) var layout: KeyboardLayout
    private var style: KeyboardStyle
    private var keyViews: [KeyView] = []
    private let callout = KeyCalloutView()
    private var calloutOwner: Int?
    let sideList = T9SideList()

    private struct Tracked {
        var index: Int
        var start: CGPoint
        var alternate = false
        var cursorMode = false
        var lastCursorX: CGFloat = 0
        var fired = false
        var deleteSwipe: DeleteSwipe = .none
    }
    private enum DeleteSwipe { case none, up, down }
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var globeTouch: ObjectIdentifier?
    private var repeatTimer: Timer?

    init(layout: KeyboardLayout, style: KeyboardStyle) {
        self.layout = layout
        self.style = style
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        callout.hide()
        sideList.onSelect = { [weak self] index in self?.onSideListSelect?(index) }
        addSubview(sideList)
        rebuild()
        addSubview(callout)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(layout: KeyboardLayout, style: KeyboardStyle) {
        let styleChanged = style != self.style
        let sameShape = layout.keys.count == self.layout.keys.count
            && zip(layout.keys, self.layout.keys).allSatisfy {
                $0.x == $1.x && $0.y == $1.y && $0.width == $1.width && $0.height == $1.height
            }
        self.layout = layout
        self.style = style
        if sameShape {
            for (view, key) in zip(keyViews, layout.keys) { view.update(model: key.model, style: style) }
            if styleChanged { sideList.style = style }
        } else {
            cancelAllTouches()
            rebuild()
        }
        setNeedsLayout()
    }

    private func rebuild() {
        keyViews.forEach { $0.removeFromSuperview() }
        keyViews = layout.keys.map { KeyView(model: $0.model, style: style) }
        for v in keyViews { insertSubview(v, belowSubview: callout.superview == nil ? sideList : callout) }
        sideList.style = style
        sideList.isHidden = layout.sideList == nil
    }

    // MARK: geometry

    private struct Grid { var x: CGFloat; var y: CGFloat; var unit: CGFloat; var row: CGFloat }

    private func grid() -> Grid {
        let gx = style.keyGap, gy = style.rowGap
        let areaW = bounds.width - 2 * style.sideInset + gx
        let areaH = bounds.height - style.topInset - style.bottomInset + gy
        return Grid(x: style.sideInset - gx / 2, y: style.topInset - gy / 2,
                    unit: areaW / max(layout.columns, 1), row: areaH / CGFloat(max(layout.rows, 1)))
    }

    private func frame(for k: PlacedKey, in g: Grid) -> CGRect {
        CGRect(x: g.x + k.x * g.unit, y: g.y + k.y * g.row, width: k.width * g.unit, height: k.height * g.row)
            .insetBy(dx: style.keyGap / 2, dy: style.rowGap / 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let g = grid()
        for (view, key) in zip(keyViews, layout.keys) {
            view.frame = frame(for: key, in: g)
        }
        if let side = layout.sideList {
            sideList.frame = CGRect(x: g.x + side.minX * g.unit, y: g.y + side.minY * g.row,
                                    width: side.width * g.unit, height: side.height * g.row)
                .insetBy(dx: style.keyGap / 2, dy: style.rowGap / 2)
        }
    }

    /// The key nearest to `p`, so the gaps between keys still register.
    private func keyIndex(at p: CGPoint) -> Int? {
        if !sideList.isHidden, sideList.frame.contains(p) { return nil }
        var best: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (i, v) in keyViews.enumerated() {
            let f = v.frame
            let dx = max(f.minX - p.x, 0, p.x - f.maxX)
            let dy = max(f.minY - p.y, 0, p.y - f.maxY)
            let d = dx * dx + dy * dy
            if d < bestDistance { bestDistance = d; best = i }
        }
        return best
    }

    // MARK: touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let p = touch.location(in: self)
            guard let i = keyIndex(at: p) else { continue }
            let model = keyViews[i].model
            let id = ObjectIdentifier(touch)

            if model.action == .nextKeyboard {
                globeTouch = id
                press(i)
                onKeyDown?(model)
                onGlobe?(self, event)
                continue
            }
            // A new key while another is held: commit the earlier one now.
            for (otherID, other) in tracked where !other.fired {
                let m = keyViews[other.index].model
                if m.repeats || m.action == .shift || other.cursorMode { continue }
                fire(other)
                release(other.index)
                tracked.removeValue(forKey: otherID)
            }

            var t = Tracked(index: i, start: p)
            press(i)
            onPress?(model)
            onKeyDown?(model)
            if model.action == .shift {
                onAction?(.shift)
                t.fired = true
            } else if model.repeats {
                onAction?(model.action)
                t.fired = true
                startRepeat(model)
            }
            tracked[id] = t
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if id == globeTouch { onGlobe?(self, event); continue }
            guard var t = tracked[id] else { continue }
            let p = touch.location(in: self)
            let model = keyViews[t.index].model

            if model.action == .backspace {
                let dy = p.y - t.start.y
                let swipe: DeleteSwipe = dy < -26 ? .up : (dy > 26 ? .down : .none)
                if swipe != t.deleteSwipe {
                    t.deleteSwipe = swipe
                    if swipe == .none {
                        callout.hide()
                        calloutOwner = nil
                    } else {
                        stopRepeat()
                        onKeyDown?(model)
                        showCallout(text: swipe == .up ? "清空" : "恢复", for: t.index, force: true)
                    }
                }
            } else if model.action == .space, cursorDragEnabled {
                if !t.cursorMode, abs(p.x - t.start.x) > 14 {
                    t.cursorMode = true
                    t.lastCursorX = p.x
                }
                if t.cursorMode {
                    let step: CGFloat = 9
                    let delta = Int((p.x - t.lastCursorX) / step)
                    if delta != 0 {
                        onCursorMove?(delta)
                        t.lastCursorX += CGFloat(delta) * step
                    }
                }
            } else if let alt = model.alternate, abs(t.start.y - p.y) > 22 {
                if !t.alternate {
                    t.alternate = true
                    showCallout(text: alt, for: t.index)
                }
            } else if !model.repeats, model.action != .shift, !t.fired,
                      let j = keyIndex(at: p), j != t.index,
                      Self.canSlide(keyViews[j].model) {
                release(t.index)
                t.index = j
                t.alternate = false
                press(j)
            }
            tracked[id] = t
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if id == globeTouch {
                onGlobe?(self, event)
                globeTouch = nil
                releaseAll(where: { $0.model.action == .nextKeyboard })
                continue
            }
            guard let t = tracked.removeValue(forKey: id) else { continue }
            if keyViews[t.index].model.repeats { stopRepeat() }
            switch t.deleteSwipe {
            case .up: onAction?(.clearAll)
            case .down: onAction?(.restoreDeleted)
            case .none: break
            }
            if !t.fired, !t.cursorMode { fire(t) }
            release(t.index)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where ObjectIdentifier(touch) == globeTouch {
            onGlobe?(self, event)
            globeTouch = nil
        }
        cancelAllTouches()
    }

    private static func canSlide(_ m: KeyModel) -> Bool {
        switch m.role {
        case .character, .t9: return true
        default: return false
        }
    }

    private func fire(_ t: Tracked) {
        let model = keyViews[t.index].model
        guard model.enabled else { return }
        if t.alternate, let alt = model.alternate {
            onAction?(.character(alt))
        } else {
            onAction?(model.action)
        }
    }

    private func cancelAllTouches() {
        stopRepeat()
        for t in tracked.values where t.index < keyViews.count { release(t.index) }
        tracked.removeAll()
        globeTouch = nil
        callout.hide()
        calloutOwner = nil
    }

    // MARK: visuals

    private func press(_ i: Int) {
        let v = keyViews[i]
        if calloutsEnabled, v.model.callout {
            v.showsCallout = true
            showCallout(text: v.model.title, for: i)
        }
        v.isPressed = true
    }

    private func release(_ i: Int) {
        guard i < keyViews.count else { return }
        keyViews[i].isPressed = false
        keyViews[i].showsCallout = false
        if calloutOwner == i {
            callout.hide()
            calloutOwner = nil
        }
    }

    private func releaseAll(where predicate: (KeyView) -> Bool) {
        for (i, v) in keyViews.enumerated() where predicate(v) { release(i) }
    }

    private func showCallout(text: String, for i: Int, force: Bool = false) {
        guard calloutsEnabled || force else { return }
        callout.show(text: text, keyRect: keyViews[i].frame, container: bounds, style: style)
        calloutOwner = i
        bringSubviewToFront(callout)
    }

    // MARK: key repeat

    private func startRepeat(_ model: KeyModel) {
        stopRepeat()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.beginFastRepeat(model) }
        }
    }

    /// Every repeated character gets the same tap of feedback as a key press.
    private func beginFastRepeat(_ model: KeyModel) {
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onKeyDown?(model)
                self.onAction?(model.action)
            }
        }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}

/// 九键 left column: punctuation when idle, matching syllables while typing.
final class T9SideList: UIView {
    var onSelect: ((Int) -> Void)?
    var style: KeyboardStyle? { didSet { applyStyle() } }

    private let scroll = UIScrollView()
    private var labels: [UILabel] = []
    private var separators: [UIView] = []
    private(set) var items: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        clipsToBounds = true
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        addSubview(scroll)
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ new: [String]) {
        guard new != items else { return }
        items = new
        labels.forEach { $0.removeFromSuperview() }
        separators.forEach { $0.removeFromSuperview() }
        labels = new.map { text in
            let l = UILabel()
            l.text = text
            l.textAlignment = .center
            l.adjustsFontSizeToFitWidth = true
            l.minimumScaleFactor = 0.6
            scroll.addSubview(l)
            return l
        }
        separators = new.dropLast().map { _ in
            let v = UIView()
            scroll.addSubview(v)
            return v
        }
        scroll.contentOffset = .zero
        applyStyle()
        setNeedsLayout()
    }

    private var rowHeight: CGFloat { max(34, bounds.height / 4) }

    private func applyStyle() {
        guard let style else { return }
        backgroundColor = style.functionKey
        layer.cornerRadius = style.keyCornerRadius
        for l in labels {
            l.textColor = style.keyText
            l.font = .systemFont(ofSize: 16, weight: .regular)
        }
        separators.forEach { $0.backgroundColor = style.separator }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let h = rowHeight
        let hair = 1 / max(traitCollection.displayScale, 1)
        for (i, l) in labels.enumerated() {
            l.frame = CGRect(x: 4, y: CGFloat(i) * h, width: bounds.width - 8, height: h)
        }
        for (i, s) in separators.enumerated() {
            s.frame = CGRect(x: 8, y: CGFloat(i + 1) * h - hair / 2, width: bounds.width - 16, height: hair)
        }
        scroll.contentSize = CGSize(width: bounds.width, height: CGFloat(labels.count) * h)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let y = g.location(in: scroll).y
        let i = Int(y / rowHeight)
        guard i >= 0, i < labels.count else { return }
        let l = labels[i]
        UIView.animate(withDuration: 0.08, animations: { l.alpha = 0.4 }) { _ in
            UIView.animate(withDuration: 0.15) { l.alpha = 1 }
        }
        onSelect?(i)
    }
}
