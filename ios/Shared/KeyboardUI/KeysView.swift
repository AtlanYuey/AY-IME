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
/// the cursor. Keys with `choices` show them in a bubble when held; the language key does so as soon
/// as the finger moves up. The globe is a real button: iOS switches the keyboard and shows the list
/// of keyboards only for touches that belong to the view it is given.
final class KeysView: UIView {
    var onAction: ((KeyAction) -> Void)?
    var onKeyDown: ((KeyModel) -> Void)?           // feedback: every press and repeat
    var onPress: ((KeyModel) -> Void)?             // a finger lands on a key
    var onTouch: (() -> Void)?                     // … and before that: what other fingers rest on counts now
    var onDisabledKey: (() -> Void)?               // it was a key that is off; it may be on by now
    var onGlobe: ((UIView, UIEvent) -> Void)?       // every touch on the globe, and the view that has it
    var onCursorMove: ((Int) -> Void)?
    var onCursorMoveVertical: ((Int) -> Void)?
    var onCursorModeChange: ((Bool) -> Void)?
    var onChoice: (() -> Void)?                    // feedback: another thing in the bubble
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
    private let choices = KeyChoicesView()
    private var calloutOwner: Int?
    private var calloutHideWork: DispatchWorkItem?
    let sideList = T9SideList()

    private struct Tracked {
        var index: Int
        var start: CGPoint
        var time: TimeInterval
        var typing = false             // landed right after another key
        var alternate = false          // moved up or down, far enough for the small character
        var down = false               // … down
        var choosing = false           // the bubble with the choices is open
        var aimed = false              // … and the finger has moved since
        var cursorMode = false
        var caretMoved = false
        var lastCursorX: CGFloat = 0
        var lastCursorY: CGFloat = 0
        var fired = false
        var deleteSwipe: DeleteSwipe = .none
        var shiftChordUsed = false
    }
    private enum DeleteSwipe { case none, up, down }
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var lastLanding: TimeInterval = 0
    private let globe = UIButton(type: .custom)   // lies over its key and shows nothing itself
    private var layoutGeneration = 0
    nonisolated(unsafe) private var repeatTimer: Timer?
    nonisolated(unsafe) private var spaceHoldTimer: Timer?
    nonisolated(unsafe) private var choiceTimer: Timer?

    init(layout: KeyboardLayout, style: KeyboardStyle) {
        self.layout = layout
        self.style = style
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        callout.hide()
        sideList.onSelect = { [weak self] index in self?.onSideListSelect?(index) }
        sideList.onTouch = { [weak self] in self?.commitWaiting() }
        addSubview(sideList)
        globe.isAccessibilityElement = false   // its key is
        globe.addTarget(self, action: #selector(globeTouched(_:with:)), for: .allTouchEvents)
        addSubview(globe)
        rebuild()
        addSubview(callout)
        addSubview(choices)
    }

    deinit {
        choiceTimer?.invalidate()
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
        for v in keyViews { insertSubview(v, belowSubview: globe) }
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
        globe.isHidden = globeIndex == nil
        if let i = globeIndex { globe.frame = keyViews[i].frame }
    }

    /// Touches near the globe are the button's from the start, also beside its key.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        guard hit === self || hit === globe else { return hit }
        guard let i = keyIndex(at: point), keyViews[i].model.action == .nextKeyboard else { return self }
        return globe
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
        guard Self.canSlide(from.model) else { return nil }   // the other keys are buttons, see `isOff`
        let dx = abs(p.x - t.start.x), dy = abs(p.y - t.start.y)
        guard dx > from.frame.width * 0.6 || (from.model.alternate == nil && dy > from.frame.height * 0.6),
              from.model.alternate == nil || dx >= dy,
              let j = keyIndex(at: p), j != t.index, j < keyViews.count, Self.canSlide(keyViews[j].model) else { return nil }
        return j
    }

    /// The finger left a key that is a button (return, 123, 中英): letting go there does nothing.
    private func isOff(_ t: Tracked, at p: CGPoint) -> Bool {
        let key = keyViews[t.index]
        guard !Self.canSlide(key.model), key.model.role != .space, !key.model.repeats, key.model.action != .shift else { return false }
        return !key.frame.insetBy(dx: -24, dy: -24).contains(p)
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

    /// Another finger landed, on a key or on a candidate: what the earlier ones pressed counts now.
    func commitWaiting() {
        let generation = layoutGeneration
        for (id, t) in tracked.filter({ !$0.value.fired }) {
            guard layoutGeneration == generation, t.index < keyViews.count else { break }
            let model = keyViews[t.index].model
            if model.repeats || model.action == .shift || t.cursorMode { continue }
            tracked.removeValue(forKey: id)
            release(t.index, linger: false)
            fire(t)
            if t.choosing { choices.hide() }
        }
    }

    /// A key was pressed a moment ago.
    var isTyping: Bool { ProcessInfo.processInfo.systemUptime - lastLanding < 0.5 }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            let p = touch.location(in: self)
            guard keyIndex(at: p) != nil else { continue }
            onTouch?()
            sideList.finishTap()
            guard let initialIndex = keyIndex(at: p), initialIndex < keyViews.count else { continue }
            if !keyViews[initialIndex].model.enabled { onDisabledKey?() }
            guard initialIndex < keyViews.count, keyViews[initialIndex].model.enabled else { continue }
            let id = ObjectIdentifier(touch)

            commitWaiting()

            // Re-resolve the new touch if committing the earlier key rebuilt the layout.
            guard let i = landingIndex(at: p), i < keyViews.count else { continue }
            let model = keyViews[i].model
            guard model.enabled else { continue }

            var t = Tracked(index: i, start: p, time: touch.timestamp, typing: touch.timestamp - lastLanding < Flick.typingInterval,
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
            } else if !model.choices.isEmpty {
                startChoiceHold(touchID: id, after: model.alternate == nil ? 0.3 : 0.4)
            }
            tracked[id] = t
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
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
                if !t.cursorMode, Tap.dragsCaret(moved: hypot(p.x - t.start.x, p.y - t.start.y), seconds: touch.timestamp - t.time) {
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
                        t.caretMoved = true
                        onCursorMove?(deltaX)
                        t.lastCursorX += CGFloat(deltaX) * stepX
                    }
                    let stepY: CGFloat = 22
                    let deltaY = Int((p.y - t.lastCursorY) / stepY)
                    if deltaY != 0 {
                        t.caretMoved = true
                        onCursorMoveVertical?(deltaY)
                        t.lastCursorY += CGFloat(deltaY) * stepY
                    }
                }
            } else if t.choosing {
                aim(&t, at: p)
            } else if !model.choices.isEmpty, model.alternate == nil {   // the language key
                let up = t.start.y - p.y
                if up > 9, up > abs(p.x - t.start.x) * 0.6 {
                    openChoices(&t)
                    aim(&t, at: p)
                } else {
                    keyViews[t.index].isPressed = !isOff(t, at: p)
                }
            } else if model.alternate != nil {
                let flicks = isFlick(t, at: p)
                if flicks {
                    let down = p.y > t.start.y
                    if !t.alternate || t.down != down, let alt = Self.alternate(model, down: down) {
                        t.alternate = true
                        t.down = down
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
            } else if !model.repeats, model.action != .shift, !t.fired {
                keyViews[t.index].isPressed = !isOff(t, at: p)
            }
            tracked[id] = t
        }
    }

    private static func alternate(_ model: KeyModel, down: Bool) -> String? {
        down ? model.alternateDown ?? model.alternate : model.alternate
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var t = tracked.removeValue(forKey: id) else { continue }
            guard t.index < keyViews.count else { continue }
            let model = keyViews[t.index].model
            // A quick flick can end between two reports of its position.
            let p = touch.location(in: self)
            if t.choosing {
                aim(&t, at: p)
            } else if !model.choices.isEmpty, model.alternate == nil, t.start.y - p.y > 24, t.start.y - p.y > abs(p.x - t.start.x) {
                openChoices(&t)
                aim(&t, at: p)
            } else if model.alternate != nil {
                t.alternate = isFlick(t, at: p)
                t.down = p.y > t.start.y
            }
            stopChoiceHold()
            let off = !t.choosing && isOff(t, at: p)
            if model.repeats { stopRepeat() }
            if model.action == .space { stopSpaceHold() }
            if t.cursorMode {
                onCursorModeChange?(false)
                if Tap.isSlowSpace(caretMoved: t.caretMoved, seconds: touch.timestamp - t.time) { t.cursorMode = false }
            }
            if model.action == .shift && t.shiftChordUsed { onShiftChordEnd?() }
            switch t.deleteSwipe {
            case .up: onAction?(.clearAll)
            case .down: onAction?(.restoreDeleted)
            case .none: break
            }
            let shouldLinger = model.callout && !t.cursorMode && !t.choosing && t.deleteSwipe == .none
            release(t.index, linger: shouldLinger)
            if !t.fired, !t.cursorMode, !off { fire(t) }
            if t.choosing { choices.hide() }
        }
    }

    /// The system takes a touch away, for a gesture of its own. The other fingers stay, and a letter
    /// that was only tapped is typed.
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let t = tracked.removeValue(forKey: id), t.index < keyViews.count else { continue }
            let model = keyViews[t.index].model
            if model.repeats { stopRepeat() }
            if model.action == .space { stopSpaceHold() }
            stopChoiceHold()
            if t.choosing { choices.hide() }
            if t.cursorMode { onCursorModeChange?(false) }
            if model.action == .shift && t.shiftChordUsed { onShiftChordEnd?() }
            release(t.index, linger: false)
            let p = touch.location(in: self)
            if !t.fired, !t.cursorMode, !t.alternate, !t.choosing, Self.types(model),
               Tap.survivesCancel(moved: hypot(p.x - t.start.x, p.y - t.start.y), seconds: touch.timestamp - t.time) { fire(t) }
        }
    }

    /// Keys that only write; none that sends a message or leaves the keyboard.
    private static func types(_ m: KeyModel) -> Bool {
        switch m.action {
        case .character, .t9Digit, .t9Separator, .space: return true
        default: return false
        }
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
        if t.choosing {
            if let i = choices.selected, i < model.choices.count {
                onAction?(model.choices[i].action)
            } else if !t.aimed, ProcessInfo.processInfo.systemUptime - t.time < 0.6 {
                onAction?(model.action)   // a slow tap
            }
        } else if t.alternate, let alt = Self.alternate(model, down: t.down) {
            onAction?(.character(alt))
        } else {
            onAction?(model.action)
        }
    }

    func cancelAllTouches() {
        stopRepeat()
        stopSpaceHold()
        stopChoiceHold()
        choices.hide()
        let hadCursor = tracked.values.contains { $0.cursorMode }
        for t in tracked.values where t.index < keyViews.count { release(t.index, linger: false) }
        tracked.removeAll()
        releaseGlobe()
        hideCalloutImmediately()
        if hadCursor { onCursorModeChange?(false) }
    }

    // MARK: the globe

    @objc private func globeTouched(_ sender: UIButton, with event: UIEvent) {
        switch event.touches(for: sender)?.first?.phase {
        case .began: pressGlobe()
        case .ended, .cancelled: releaseGlobe()
        default: break
        }
        onGlobe?(sender, event)
    }

    private func pressGlobe() {
        onTouch?()
        sideList.finishTap()
        commitWaiting()
        guard let i = globeIndex, !keyViews[i].isPressed else { return }
        press(i)
        onKeyDown?(keyViews[i].model)
    }

    private func releaseGlobe() {
        if let i = globeIndex { release(i) }
    }

    private var globeIndex: Int? { keyViews.firstIndex { $0.model.action == .nextKeyboard } }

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

    private func showCallout(text: String, for i: Int, force: Bool = false) {
        guard (calloutsEnabled || force), i < keyViews.count else { return }
        calloutHideWork?.cancel()
        calloutHideWork = nil
        // The balloon may cover the bar above the keys, up to the edge of the keyboard.
        let keyboard = superview.map { convert($0.bounds, from: $0) } ?? bounds
        callout.show(text: text, keyRect: keyViews[i].frame, container: keyboard, style: style)
        calloutOwner = i
        bringSubviewToFront(callout)
    }

    // MARK: the bubble with choices

    private func startChoiceHold(touchID: ObjectIdentifier, after seconds: TimeInterval) {
        stopChoiceHold()
        choiceTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var t = self.tracked[touchID], !t.choosing, !t.alternate, !t.fired, t.index < self.keyViews.count,
                      !self.keyViews[t.index].model.choices.isEmpty else { return }
                self.openChoices(&t)
                // Held on a letter: its accent. On the language key nothing is chosen until the finger moves.
                if self.keyViews[t.index].model.alternate != nil { self.choices.select(0) }
                self.tracked[touchID] = t
            }
        }
    }

    private func stopChoiceHold() {
        choiceTimer?.invalidate()
        choiceTimer = nil
    }

    private func openChoices(_ t: inout Tracked) {
        stopChoiceHold()
        t.choosing = true
        hideCalloutImmediately()
        keyViews[t.index].showsCallout = false
        let keyboard = superview.map { convert($0.bounds, from: $0) } ?? bounds
        choices.show(keyViews[t.index].model.choices, keyRect: keyViews[t.index].frame, container: keyboard, style: style)
        bringSubviewToFront(choices)
        onChoice?()
    }

    /// The finger chooses by its column, wherever it is above the lower edge of the key; below, nothing.
    private func aim(_ t: inout Tracked, at p: CGPoint) {
        if !t.aimed {
            guard hypot(p.x - t.start.x, p.y - t.start.y) > 9 else { return }
            t.aimed = true
        }
        let choice = p.y > keyViews[t.index].frame.maxY + 6 ? nil : choices.choice(at: p)
        guard choice != choices.selected else { return }
        choices.select(choice)
        if choice != nil { onChoice?() }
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
final class T9SideList: UIView, UIScrollViewDelegate {
    var onSelect: ((Int) -> Void)?
    var onTouch: (() -> Void)?
    var style: KeyboardStyle? { didSet { applyStyle() } }

    private let scroll = UIScrollView()
    private var labels: [UILabel] = []
    private var separators: [UIView] = []
    private(set) var items: [String] = []
    private var taps: TapTracker!

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        clipsToBounds = true
        scroll.keepEdgesSharp()
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        addSubview(scroll)
        scroll.delegate = self
        taps = TapTracker(on: self, scroll: scroll, vertical: true)
        taps.onTouch = { [weak self] in self?.onTouch?() }
        taps.item = { [weak self] p in
            guard let self else { return nil }
            let i = Int((self.convert(p, to: self.scroll).y / self.rowHeight).rounded(.down))
            return self.items.indices.contains(i) ? i : nil
        }
        taps.onSelect = { [weak self] i in self?.select(i) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setItems(_ new: [String]) {
        guard new != items else { return }
        items = new
        taps.listChanged()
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

    func scrollViewDidScroll(_ scrollView: UIScrollView) { taps.scrolled() }

    /// A key was pressed: what another finger still rests on comes first.
    func finishTap() { taps.finish() }

    private func select(_ i: Int) {
        guard labels.indices.contains(i) else { return }
        let l = labels[i]
        UIView.animate(withDuration: 0.08, animations: { l.alpha = 0.4 }) { _ in
            UIView.animate(withDuration: 0.15) { l.alpha = 1 }
        }
        onSelect?(i)
    }
}
