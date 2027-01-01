import UIKit
import UIKit.UIGestureRecognizerSubclass

extension UIScrollView {
    /// iOS 27 blurs whatever lies near an edge of a scrolling view, as if a bar were above it. In a
    /// keyboard that is the upper half of the candidates.
    func keepEdgesSharp() {
        guard #available(iOS 26, *) else { return }
        for edge in [topEdgeEffect, leftEdgeEffect, bottomEdgeEffect, rightEdgeEffect] { edge.isHidden = true }
    }
}

/// Taps on the items of a list that can scroll: candidates, the syllables of the nine keys.
///
/// The selection of a collection view gives a tap up when the finger slips ten points, when the list
/// is filled anew under it (the last letter is still being lifted) and while the list swings back.
/// Somebody who types fast does all of that all the time. Here the tap belongs to the finger: it
/// counts when it ends, or as soon as another finger lands on a key.
@MainActor
final class TapTracker {
    /// The item at a place in the view.
    var item: ((CGPoint) -> Int?)?
    var onSelect: ((Int) -> Void)?
    /// A finger lands: whatever other fingers have pressed comes first. May change the list.
    var onTouch: (() -> Void)?
    /// The item that shows as pressed.
    var onHighlight: ((Int?) -> Void)?
    /// Feedback: a finger rests on an item.
    var onPress: (() -> Void)? {
        get { press.onPress }
        set { press.onPress = newValue }
    }

    private struct Finger {
        var item: Int
        var list: Int
        var start: CGPoint
        var time: TimeInterval
        var along: CGFloat = 0
        var across: CGFloat = 0
        var rests = true

        mutating func move(to p: CGPoint, vertical: Bool) {
            let dx = abs(p.x - start.x), dy = abs(p.y - start.y)
            along = max(along, vertical ? dy : dx)
            across = max(across, vertical ? dx : dy)
        }

        func counts(_ now: TimeInterval) -> Bool {
            Tap.counts(along: along, across: across, seconds: now - time)
        }
    }
    private weak var view: UIView?
    private weak var scroll: UIScrollView?
    private let vertical: Bool
    private let press = CandidatePress()
    private var fingers: [ObjectIdentifier: Finger] = [:]
    private var list = 0
    private var lastOffset: CGFloat = 0
    private var lastScroll: TimeInterval = 0
    private var speed: CGFloat = 0

    init(on view: UIView, scroll: UIScrollView, vertical: Bool) {
        self.view = view
        self.scroll = scroll
        self.vertical = vertical
        view.addGestureRecognizer(TouchWatcher(tracker: self))
    }

    /// Other items are in the list now; not when some were only added at the end.
    func listChanged() {
        list += 1
        onHighlight?(nil)
    }

    /// To be told by the scroll view's delegate: a tap on a list that still runs only stops it.
    func scrolled() {
        guard let scroll else { return }
        let offset = vertical ? scroll.contentOffset.y : scroll.contentOffset.x
        let now = CACurrentMediaTime()
        speed = now > lastScroll ? abs(offset - lastOffset) / CGFloat(max(now - lastScroll, 1.0 / 120)) : speed
        lastOffset = offset
        lastScroll = now
    }

    private var isRunning: Bool {
        guard let scroll, scroll.isDecelerating, CACurrentMediaTime() - lastScroll < 0.1, speed > 120 else { return false }
        // Swinging back at an end is no running: the items are where they will stay, nearly.
        return vertical
            ? scroll.contentOffset.y >= 0 && scroll.contentOffset.y <= scroll.contentSize.height - scroll.bounds.height
            : scroll.contentOffset.x >= 0 && scroll.contentOffset.x <= scroll.contentSize.width - scroll.bounds.width
    }

    /// Another finger landed, here or on a key: a tap that has not ended counts now.
    func finish() {
        let now = ProcessInfo.processInfo.systemUptime
        for (id, finger) in fingers.sorted(by: { $0.value.time < $1.value.time }) where finger.counts(now) {
            fingers.removeValue(forKey: id)
            select(finger)
        }
    }

    /// The finger did something else, a long press.
    func drop() {
        fingers.removeAll()
        press.ended()
        onHighlight?(nil)
    }

    // MARK: touches

    fileprivate func began(_ touch: UITouch) {
        guard let view else { return }
        let running = isRunning
        finish()
        onTouch?()
        let p = touch.location(in: view)
        guard !running, let index = item?(p) else { return }
        fingers[ObjectIdentifier(touch)] = Finger(item: index, list: list, start: p, time: touch.timestamp)
        onHighlight?(index)
        press.began()
    }

    fileprivate func moved(_ touch: UITouch) {
        guard let view, var finger = fingers[ObjectIdentifier(touch)] else { return }
        finger.move(to: touch.location(in: view), vertical: vertical)
        if finger.rests, !Tap.rests(along: finger.along, across: finger.across) {
            finger.rests = false
            press.ended()
            onHighlight?(nil)
        }
        fingers[ObjectIdentifier(touch)] = finger
    }

    fileprivate func ended(_ touch: UITouch, cancelled: Bool) {
        guard let view, var finger = fingers.removeValue(forKey: ObjectIdentifier(touch)) else { return }
        finger.move(to: touch.location(in: view), vertical: vertical)
        let seconds = touch.timestamp - finger.time
        if finger.counts(touch.timestamp),
           !cancelled || Tap.survivesCancel(moved: max(finger.along, finger.across), seconds: seconds) {
            select(finger)
        } else {
            press.ended()
            onHighlight?(nil)
        }
    }

    private func select(_ finger: Finger) {
        // The list was filled anew: what lies there now.
        let chosen = finger.list == list ? finger.item : item?(finger.start)
        if let pan = scroll?.panGestureRecognizer, pan.state == .began || pan.state == .changed {
            pan.isEnabled = false   // it was no scrolling, so nothing runs on
            pan.isEnabled = true
        }
        onHighlight?(nil)
        guard let chosen else { return press.ended() }
        press.selected()
        onSelect?(chosen)
    }
}

/// Sees the touches in a view and its subviews, and keeps out of everybody's way.
private final class TouchWatcher: UIGestureRecognizer {
    weak var tracker: TapTracker?

    init(tracker: TapTracker) {
        self.tracker = tracker
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) { tracker?.began(touch) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { tracker?.moved(touch) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { tracker?.ended(touch, cancelled: false) }
        rest(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { tracker?.ended(touch, cancelled: true) }
        rest(event)
    }

    /// Ready for the next touches once the last finger is up.
    private func rest(_ event: UIEvent) {
        let all = event.touches(for: self) ?? []
        if all.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) { state = .failed }
    }
}
