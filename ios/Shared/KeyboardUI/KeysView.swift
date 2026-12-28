import UIKit

/// Lays out the keys of a `KeyboardLayout` and turns touches into `KeyAction`s.
///
/// Behaviour follows the system keyboard: a key fires on touch-up, a new touch
/// commits the previous one immediately (fast two-thumb typing), the finger may
/// slide onto a neighbouring key (a real slide: a fingertip that rolls stays on its key),
/// likely letters have larger touch areas (`KeyTargets`), delete repeats while held (with a tick of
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
    var onCursorMoveVertical: ((Int) -> Void)?
    var onCursorModeChange: ((Bool) -> Void)?
    var onShiftChordEnd: (() -> Void)?
    var onSideListSelect: ((Int) -> Void)?
    /// How unlikely each letter a…z is now (-ln p); nil: every key counts the same.
    var letterCosts: (() -> [Double]?)?

    var calloutsEnabled = true
    var cursorDragEnabled = true

    private(set) var layout: KeyboardLayout
    private var style: KeyboardStyle
    private var keyViews: [KeyView] = []
    private let callout = KeyCalloutView()
    private var calloutOwner: Int?
    private var calloutHideWork: DispatchWorkItem?
    let sideList = T9SideList()

    private struct Tracked {
        var index: Int
        var start: CGPoint
        var typing = false             // landed right after another key
        var alternate = false
        var cursorMode = false
        var lastCursorX: CGFloat = 0
        var lastCursorY: CGFloat = 0
        var fired = false
        var deleteSwipe: DeleteSwipe = .none
        var shiftChordUsed = false
    }
    private enum DeleteSwipe { case none, up, down }
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var lastLanding: TimeInterval = 0
    private var globeTouch: ObjectIdentifier?
    private var globeKeyIndex: Int?
    private var layoutGeneration = 0
    nonisolated(unsafe) private var repeatTimer: Timer?
    nonisolated(unsafe) private var spaceHoldTimer: Timer?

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

    deinit {
        repeatTimer?.invalidate()
        spaceHoldTimer?.invalidate()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { cancelAllTouches() }
    }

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
        layoutGeneration += 1
        keyViews.forEach { $0.removeFromSuperview() }
        keyViews = layout.keys.map { KeyView(model: $0.model, style: style) }
        for v in keyViews { insertSubview(v, belowSubview: callout.superview == nil ? sideList : callout) }
        sideList.style = style
        sideList.isHidden = layout.sideList == nil
    }

    // MARK: geometry

    private var rowGap: CGFloat { layout.isPad ? min(style.padRowGap, style.rowGap) : style.rowGap }

    private struct Grid { var x: CGFloat; var y: CGFloat; var unit: CGFloat; var row: CGFloat }

    private func grid() -> Grid {
        let gx = style.keyGap, gy = rowGap
        let areaW = bounds.width - 2 * style.sideInset + gx
        let areaH = bounds.height - style.topInset - style.bottomInset + gy
        return Grid(x: style.sideInset - gx / 2, y: style.topInset - gy / 2,
                    unit: areaW / max(layout.columns, 1), row: areaH / CGFloat(max(layout.rows, 1)))
    }

    private func frame(for k: PlacedKey, in g: Grid) -> CGRect {
        CGRect(x: g.x + k.x * g.unit, y: g.y + k.y * g.row, width: k.width * g.unit, height: k.height * g.row)
            .insetBy(dx: style.keyGap / 2, dy: rowGap / 2)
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
                .insetBy(dx: style.keyGap / 2, dy: rowGap / 2)
        }
    }

    /// The key nearest to `p`, bounded so off-keyboard touches do not register.
    private func keyIndex(at p: CGPoint) -> Int? {
        if !sideList.isHidden, sideList.frame.contains(p) { return nil }
        var best: Int?
        var bestDistance: CGFloat = 44 * 44
        for (i, v) in keyViews.enumerated() {
            let f = v.frame
            let dx = max(f.minX - p.x, 0, p.x - f.maxX)
            let dy = max(f.minY - p.y, 0, p.y - f.maxY)
            let d = dx * dx + dy * dy
            if d < bestDistance { bestDistance = d; best = i }
        }
        return best
    }

    /// The key meant by a finger that lands at `p`: the nearest one, or between two letters the one
    /// that fits the text better. Never takes anything from the other keys.
    private func landingIndex(at p: CGPoint) -> Int? {
        guard let nearest = keyIndex(at: p), nearest < keyViews.count,
              Self.letter(keyViews[nearest].model) != nil, let costs = letterCosts?() else { return keyIndex(at: p) }
        var indices: [Int] = [], keys: [KeyTargets.Key] = []
        for (i, v) in keyViews.enumerated() {
            guard let letter = Self.letter(v.model) else { continue }
            indices.append(i)
            keys.append(KeyTargets.Key(letter: letter, frame: v.frame))
        }
        return KeyTargets.key(at: p, keys: keys, costs: costs).map { indices[$0] } ?? nearest
    }

    /// 0…25 for the letter keys.
    private static func letter(_ model: KeyModel) -> Int? {
        guard model.role == .character, case .character(let s) = model.action, s.utf8.count == 1, let c = s.utf8.first,
              (97...122).contains(c) else { return nil }
        return Int(c) - 97
    }

    /// The key a finger has slid to, once it has clearly left the one it landed on.
    private func slideIndex(_ t: Tracked, to p: CGPoint) -> Int? {
        let from = keyViews[t.index]
        let dx = abs(p.x - t.start.x), dy = abs(p.y - t.start.y)
        guard dx > from.frame.width * 0.6 || (from.model.alternate == nil && dy > from.frame.height * 0.6),
              from.model.alternate == nil || dx >= dy,
              let j = keyIndex(at: p), j != t.index, j < keyViews.count, Self.canSlide(keyViews[j].model) else { return nil }
        return j
    }

    private func isFlick(_ t: Tracked, at p: CGPoint) -> Bool {
        Flick.counts(dx: p.x - t.start.x, dy: p.y - t.start.y, keyHeight: keyViews[t.index].frame.height,
                     typing: t.typing, active: t.alternate)
    }

    private func markShiftChordUsed() {
        for (id, var other) in tracked where other.index < keyViews.count && keyViews[other.index].model.action == .shift {
            other.shiftChordUsed = true
            tracked[id] = other
        }
    }

    // MARK: touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let p = touch.location(in: self)
            guard let initialIndex = keyIndex(at: p), initialIndex < keyViews.count else { continue }
            let initialModel = keyViews[initialIndex].model
            guard initialModel.enabled else { continue }
            let id = ObjectIdentifier(touch)

            if initialModel.action == .nextKeyboard {
                globeTouch = id
                globeKeyIndex = initialIndex
                press(initialIndex)
                onKeyDown?(initialModel)
                onGlobe?(keyViews[initialIndex], event)
                continue
            }

            // A new key while another is held: commit the earlier one now.
            let genBefore = layoutGeneration
            let pendingOthers = tracked.filter { !$0.value.fired }
            for (otherID, other) in pendingOthers {
                guard layoutGeneration == genBefore, other.index < keyViews.count else { break }
                let m = keyViews[other.index].model
                if m.repeats || m.action == .shift || other.cursorMode { continue }
                tracked.removeValue(forKey: otherID)
                release(other.index, linger: false)
                fire(other)
            }

            // Re-resolve the new touch if committing the earlier key rebuilt the layout.
            guard let i = landingIndex(at: p), i < keyViews.count else { continue }
            let model = keyViews[i].model
            guard model.enabled else { continue }

            var t = Tracked(index: i, start: p, typing: touch.timestamp - lastLanding < Flick.typingInterval,
                            lastCursorX: p.x, lastCursorY: p.y)
            lastLanding = touch.timestamp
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
            } else if model.action == .space, cursorDragEnabled {
                startSpaceHold(touchID: id)
            }
            tracked[id] = t
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if id == globeTouch {
                let target: UIView = (globeKeyIndex.flatMap { $0 < keyViews.count ? keyViews[$0] : nil }) ?? self
                onGlobe?(target, event)
                continue
            }
            guard var t = tracked[id], t.index < keyViews.count else { continue }
            let p = touch.location(in: self)
            let model = keyViews[t.index].model

            if model.action == .backspace {
                let dy = p.y - t.start.y
                let swipe: DeleteSwipe = dy < -26 ? .up : (dy > 26 ? .down : .none)
                if swipe != t.deleteSwipe {
                    t.deleteSwipe = swipe
                    if swipe == .none {
                        hideCalloutImmediately()
                    } else {
                        stopRepeat()
                        onKeyDown?(model)
                        showCallout(text: swipe == .up ? "清空" : "恢复", for: t.index, force: true)
                    }
                }
            } else if model.action == .space, cursorDragEnabled {
                if !t.cursorMode, hypot(p.x - t.start.x, p.y - t.start.y) > 16 {
                    stopSpaceHold()
                    t.cursorMode = true
                    t.lastCursorX = p.x
                    t.lastCursorY = p.y
                    onCursorModeChange?(true)
                }
                if t.cursorMode {
                    let stepX: CGFloat = 9
                    let deltaX = Int((p.x - t.lastCursorX) / stepX)
                    if deltaX != 0 {
                        onCursorMove?(deltaX)
                        t.lastCursorX += CGFloat(deltaX) * stepX
                    }
                    let stepY: CGFloat = 22
                    let deltaY = Int((p.y - t.lastCursorY) / stepY)
                    if deltaY != 0 {
                        onCursorMoveVertical?(deltaY)
                        t.lastCursorY += CGFloat(deltaY) * stepY
                    }
                }
            } else if let alt = model.alternate {
                let flicks = isFlick(t, at: p)
                if flicks {
                    if !t.alternate {
                        t.alternate = true
                        keyViews[t.index].showsCallout = true
                        showCallout(text: alt, for: t.index, force: true)
                    }
                } else if t.alternate {
                    t.alternate = false
                    if calloutsEnabled && model.callout {
                        showCallout(text: model.title, for: t.index)
                    } else {
                        keyViews[t.index].showsCallout = false
                        hideCalloutImmediately()
                    }
                } else if !t.alternate && !model.repeats && model.action != .shift && !t.fired,
                          let j = slideIndex(t, to: p) {
                    release(t.index, linger: false)
                    t.index = j
                    t.start = p
                    press(j)
                }
            } else if !model.repeats, model.action != .shift, !t.fired, let j = slideIndex(t, to: p) {
                release(t.index, linger: false)
                t.index = j
                t.start = p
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
                let target: UIView = (globeKeyIndex.flatMap { $0 < keyViews.count ? keyViews[$0] : nil }) ?? self
                onGlobe?(target, event)
                globeTouch = nil
                globeKeyIndex = nil
                releaseAll(where: { $0.model.action == .nextKeyboard })
                continue
            }
            guard var t = tracked.removeValue(forKey: id) else { continue }
            guard t.index < keyViews.count else { continue }
            let model = keyViews[t.index].model
            // A quick flick can end between two reports of its position.
            if model.alternate != nil { t.alternate = isFlick(t, at: touch.location(in: self)) }
            if model.repeats { stopRepeat() }
            if model.action == .space { stopSpaceHold() }
            if t.cursorMode { onCursorModeChange?(false) }
            if model.action == .shift && t.shiftChordUsed { onShiftChordEnd?() }
            switch t.deleteSwipe {
            case .up: onAction?(.clearAll)
            case .down: onAction?(.restoreDeleted)
            case .none: break
            }
            let shouldLinger = model.callout && !t.cursorMode && t.deleteSwipe == .none
            release(t.index, linger: shouldLinger)
            if !t.fired, !t.cursorMode { fire(t) }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches where ObjectIdentifier(touch) == globeTouch {
            let target: UIView = (globeKeyIndex.flatMap { $0 < keyViews.count ? keyViews[$0] : nil }) ?? self
            onGlobe?(target, event)
            globeTouch = nil
            globeKeyIndex = nil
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
        guard t.index < keyViews.count else { return }
        let model = keyViews[t.index].model
        guard model.enabled else { return }
        if case .character = model.action { markShiftChordUsed() }
        if t.alternate, let alt = model.alternate {
            onAction?(.character(alt))
        } else {
            onAction?(model.action)
        }
    }

    func cancelAllTouches() {
        stopRepeat()
        stopSpaceHold()
        let hadCursor = tracked.values.contains { $0.cursorMode }
        for t in tracked.values where t.index < keyViews.count { release(t.index, linger: false) }
        tracked.removeAll()
        globeTouch = nil
        globeKeyIndex = nil
        hideCalloutImmediately()
        if hadCursor { onCursorModeChange?(false) }
    }

    // MARK: visuals

    private func press(_ i: Int) {
        guard i < keyViews.count else { return }
        calloutHideWork?.cancel()
        calloutHideWork = nil
        let v = keyViews[i]
        if calloutsEnabled, v.model.callout {
            v.showsCallout = true
            showCallout(text: v.model.title, for: i)
        } else {
            hideCalloutImmediately()
        }
        v.isPressed = true
    }

    private func release(_ i: Int, linger: Bool = false) {
        guard i < keyViews.count else { return }
        keyViews[i].isPressed = false
        keyViews[i].showsCallout = false
        if calloutOwner == i {
            if linger {
                calloutHideWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.calloutOwner == i else { return }
                        self.callout.hide()
                        self.calloutOwner = nil
                    }
                }
                calloutHideWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: work)
            } else {
                hideCalloutImmediately()
            }
        }
    }

    private func hideCalloutImmediately() {
        calloutHideWork?.cancel()
        calloutHideWork = nil
        callout.hide()
        calloutOwner = nil
    }

    private func releaseAll(where predicate: (KeyView) -> Bool) {
        for (i, v) in keyViews.enumerated() where predicate(v) { release(i, linger: false) }
    }

    private func showCallout(text: String, for i: Int, force: Bool = false) {
        guard (calloutsEnabled || force), i < keyViews.count else { return }
        calloutHideWork?.cancel()
        calloutHideWork = nil
        callout.show(text: text, keyRect: keyViews[i].frame, container: bounds, style: style)
        calloutOwner = i
        bringSubviewToFront(callout)
    }

    // MARK: spacebar hold trackpad

    private func startSpaceHold(touchID: ObjectIdentifier) {
        stopSpaceHold()
        spaceHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var t = self.tracked[touchID], !t.cursorMode, self.cursorDragEnabled else { return }
                t.cursorMode = true
                self.tracked[touchID] = t
                self.onCursorModeChange?(true)
            }
        }
    }

    private func stopSpaceHold() {
        spaceHoldTimer?.invalidate()
        spaceHoldTimer = nil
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
            let l = InkLabel()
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
            l.font = .systemFont(ofSize: l.text?.count == 1 ? 19 : 16, weight: .regular)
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
