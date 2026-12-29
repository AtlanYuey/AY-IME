#if DEBUG
import SwiftUI
import UIKit

/// The real keyboard inside the app, for the tests in the simulator, which does not let a test
/// switch to a third-party keyboard. Open with the launch argument `-keyboardTest`. Debug builds
/// only: release builds do not contain the sources of the keyboard (see project.yml).
struct KeyboardTestView: View {
    @Environment(AppModel.self) private var model

    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-keyboardTest") }

    /// `-hardwareKeyboard`: the app believes that a hardware keyboard is there; a simulator has none.
    static func attachHardwareKeyboard() {
        guard ProcessInfo.processInfo.arguments.contains("-hardwareKeyboard"),
              let services = dlopen("/System/Library/PrivateFrameworks/GraphicsServices.framework/GraphicsServices", RTLD_NOW),
              let attach = dlsym(services, "GSEventSetHardwareKeyboardAttached") else { return }
        unsafeBitCast(attach, to: (@convention(c) (UInt8, UInt8) -> Void).self)(1, 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.engineState.deployStamp > 0 && model.deployState != .deploying ? "准备好了" : "正在准备词库…")
            HStack {
                Button("拼音在候选栏") { model.settings.appearance.showPinyin = true }
                Button("拼音在输入框") { model.settings.appearance.showPinyin = false }
            }
            .buttonStyle(.bordered)
            HStack {
                Button("深色") { model.settings.appearance.theme = .dark }
                Button("浅色") { model.settings.appearance.theme = .light }
                Button("123 在左") { model.settings.keyboard.bottomRow = .numbers }
                Button("符号在左") { model.settings.keyboard.bottomRow = .symbols }
            }
            .buttonStyle(.bordered)
            if model.engineState.deployStamp > 0, model.deployState != .deploying {
                TestField(multiline: true).frame(height: 150)
                TestField(multiline: false).frame(height: 40)
                SendField().frame(height: 40)
            }
            Spacer()
        }
        .padding()
        .preferredColorScheme(model.settings.appearance.theme == .dark ? .dark : .light)
        .onAppear { TouchPlayer.watch() }
    }
}

/// Inside an app nothing tells the keyboard's view its size before it appears, and iOS takes the
/// empty frame it starts with for its height: the keyboard would be there, but 0 points high.
@MainActor private func hostedKeyboard() -> KeyboardViewController {
    let keyboard = KeyboardViewController()
    let view = keyboard.view!
    view.frame = CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: 290)
    if ProcessInfo.processInfo.arguments.contains("-fixedKeyboard") {
        (view as? UIInputView)?.allowsSelfSizing = false
    } else {
        view.translatesAutoresizingMaskIntoConstraints = false
        let height = view.heightAnchor.constraint(equalToConstant: 290)
        height.priority = UILayoutPriority(998)   // until the keyboard sets its own
        height.isActive = true
    }
    view.addGestureRecognizer(TouchRecorder(target: nil, action: nil))
    TouchPlayer.keyboards.append { [weak view] in view }
    return keyboard
}

/// Plays the fingers of a test. XCTest can do it too, but when the first of two fingers lifts, it
/// swaps them: the keyboard sees the second one jump. Here every finger keeps its number, as on a
/// phone. The test (ScreensTests.swift) leaves its plan in a file, one finger a line, each point as
/// time,x,y and the last one where the finger lifts.
@MainActor
private enum TouchPlayer {
    static var keyboards: [() -> UIView?] = []
    private static var timer: Timer?
    private static let plan = "/tmp/ayime-touches.txt"

    static func watch() {
        guard timer == nil else { return }
        try? FileManager.default.removeItem(atPath: plan)
        let timer = Timer(timeInterval: 0.03, repeats: true) { _ in MainActor.assumeIsolated { look() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private static func look() {
        guard let text = try? String(contentsOfFile: plan, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: plan)
        guard let window = keyboards.compactMap({ $0()?.window }).last, let hid = Hid(window) else {
            TouchRecorder.leave("no way to play touches")
            return
        }
        let fingers = text.split(separator: "\n").map { line in
            line.split(separator: " ").map { point in point.split(separator: ",").compactMap { Double($0) } }
        }
        guard fingers.allSatisfy({ $0.count > 1 && $0.allSatisfy { $0.count == 3 } }) else {
            TouchRecorder.leave("a plan that cannot be read")
            return
        }
        // Off the main thread, as on a phone: the fingers do not wait until the keyboard is ready.
        let thread = Thread { play(fingers, hid) }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private nonisolated static func place(_ finger: [[Double]], _ t: Double) -> CGPoint {
        for (a, b) in zip(finger, finger.dropFirst()) where t < b[0] {
            let part = max(0, (t - a[0]) / (b[0] - a[0]))
            return CGPoint(x: a[1] + (b[1] - a[1]) * part, y: a[2] + (b[2] - a[2]) * part)
        }
        return CGPoint(x: finger.last![1], y: finger.last![2])
    }

    private nonisolated static func play(_ fingers: [[[Double]]], _ hid: Hid) {
        let end = fingers.map { $0.last![0] }.max()!
        let start = CACurrentMediaTime()
        var numbers: [Int: UInt32] = [:]
        var places: [Int: CGPoint] = [:]
        while true {
            let t = CACurrentMediaTime() - start
            var touches: [Hid.Touch] = []
            for (i, finger) in fingers.enumerated() {
                // Down where it was meant to go down, even if it should have moved on already.
                let p = numbers[i] == nil ? place(finger, finger[0][0]) : place(finger, t)
                if let number = numbers[i] {
                    let lifts = t >= finger.last![0]
                    touches.append(.init(number: number, place: p, phase: lifts ? .up : p == places[i] ? .rests : .moves))
                } else if t >= finger[0][0], t < finger.last![0] {
                    let number = (UInt32(2)...).first { !numbers.values.contains($0) }!
                    numbers[i] = number
                    touches.append(.init(number: number, place: p, phase: .down))
                }
                places[i] = p
            }
            if touches.contains(where: { $0.phase != .rests }) { hid.send(touches) }
            for (i, finger) in fingers.enumerated() where t >= finger.last![0] { numbers[i] = nil }
            if t >= end { break }
            Thread.sleep(forTimeInterval: 1.0 / 60)
        }
    }
}

/// Touches the way the system hands them to an app. Private functions, for the simulator only.
private struct Hid: @unchecked Sendable {
    enum Phase { case down, moves, rests, up }
    struct Touch {
        var number: UInt32
        var place: CGPoint
        var phase: Phase
    }

    private typealias Hand = @convention(c) (
        UnsafeRawPointer?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, UInt8, UInt8, UInt32
    ) -> OpaquePointer?
    private typealias Finger = @convention(c) (
        UnsafeRawPointer?, UInt64, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, UInt8, UInt8, UInt32
    ) -> OpaquePointer?
    private typealias Append = @convention(c) (OpaquePointer, OpaquePointer, UInt32) -> Void
    private typealias SetInteger = @convention(c) (OpaquePointer, UInt32, Int) -> Void
    private typealias Address = @convention(c) (OpaquePointer, UInt32, UInt8, UInt8, UnsafeRawPointer?, Double, Float) -> Void
    private typealias Context = @convention(c) (NSObject, Selector) -> UInt32
    private typealias Enqueue = @convention(c) (NSObject, Selector, OpaquePointer) -> Void

    private let hand: Hand
    private let finger: Finger
    private let append: Append
    private let set: SetInteger
    private let address: Address
    private let context: UInt32
    private static var enqueue: Selector { NSSelectorFromString("_enqueueHIDEvent:") }

    @MainActor init?(_ window: UIWindow) {
        func find<T>(_ name: String, _: T.Type) -> T? {
            dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: T.self) }
        }
        let id = NSSelectorFromString("_contextId")
        guard let hand = find("IOHIDEventCreateDigitizerEvent", Hand.self),
              let finger = find("IOHIDEventCreateDigitizerFingerEvent", Finger.self),
              let append = find("IOHIDEventAppendEvent", Append.self),
              let set = find("IOHIDEventSetIntegerValue", SetInteger.self),
              let address = find("BKSHIDEventSetDigitizerInfo", Address.self),
              window.responds(to: id), UIApplication.shared.responds(to: Self.enqueue) else { return nil }
        self.hand = hand
        self.finger = finger
        self.append = append
        self.set = set
        self.address = address
        context = unsafeBitCast(window.method(for: id), to: Context.self)(window, id)
    }

    func send(_ touches: [Touch]) {
        let range: UInt32 = 1, touch: UInt32 = 2, position: UInt32 = 4, identity: UInt32 = 32
        func mask(_ phase: Phase) -> UInt32 {
            switch phase {
            case .down, .up: range | touch | identity
            case .moves: position
            case .rests: 0
            }
        }
        let now = mach_absolute_time()
        let down: UInt8 = touches.contains { $0.phase != .up } ? 1 : 0
        guard let event = hand(nil, now, 3, 0, 0, touches.reduce(0) { $0 | mask($1.phase) }, 0, 0, 0, 0, 0, 0, down, down, 0) else { return }
        set(event, 11 << 16 | 25, 1)   // on the display
        for t in touches {
            let on: UInt8 = t.phase == .up ? 0 : 1
            guard let child = finger(nil, now, t.number, t.number, mask(t.phase), t.place.x, t.place.y, 0, 0, 0, on, on, 0) else { continue }
            append(event, child, 0)
            Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(child)).release()
        }
        nonisolated(unsafe) let sent = event
        DispatchQueue.main.async {
            address(sent, context, 0, 0, nil, 0, 0)
            let app = UIApplication.shared
            unsafeBitCast(app.method(for: Self.enqueue), to: Enqueue.self)(app, Self.enqueue, sent)
            Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(sent)).release()
        }
    }
}

/// What the system reports about the fingers on the keyboard: it tells the test whether they
/// arrived the way they were meant.
private final class TouchRecorder: UIGestureRecognizer {
    private var known: [ObjectIdentifier: Int] = [:]
    private var count = 0
    private var last: TimeInterval = 0
    private var first: TimeInterval = 0
    private var text = ""

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { note("B", touches, event) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { note("M", touches, event) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { note("E", touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { note("C", touches, event) }

    private func note(_ what: String, _ touches: Set<UITouch>, _ event: UIEvent) {
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            if t.timestamp - last > 0.5 { text = ""; count = 0; known = [:]; first = t.timestamp }   // a new round
            last = t.timestamp
            if what == "B" { count += 1; known[ObjectIdentifier(t)] = count }
            let p = t.location(in: view)
            text += "\(what)\(known[ObjectIdentifier(t)] ?? 0)(\(Int(p.x)),\(Int(p.y)))@\(Int((t.timestamp - first) * 1000)) "
        }
        let all = event.touches(for: self) ?? []
        if all.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) {
            state = .failed
            Self.leave(text)
        }
    }

    static func leave(_ text: String) {
        DispatchQueue.global().async {
            try? text.write(toFile: "/tmp/ayime-touched.txt", atomically: true, encoding: .utf8)
        }
    }
}

/// Like the field of a chat: 发送 works only with text, and sending empties it.
private struct SendField: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextField {
        let field = Field()
        field.font = .systemFont(ofSize: 20)
        field.backgroundColor = .secondarySystemBackground
        field.returnKeyType = .send
        field.enablesReturnKeyAutomatically = true
        field.accessibilityIdentifier = "send"
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = field
        return field
    }

    func updateUIView(_ view: UITextField, context: Context) {}

    private final class Field: UITextField, UITextFieldDelegate {
        private lazy var keyboard = hostedKeyboard()
        override var inputViewController: UIInputViewController? { keyboard }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            placeholder = "已发送 " + (text ?? "")
            text = ""
            return false
        }
    }
}

private struct TestField: UIViewRepresentable {
    let multiline: Bool

    func makeUIView(context: Context) -> UIView {
        let view: UIView & UITextInputTraits
        if multiline {
            let text = TextView()
            text.font = .systemFont(ofSize: 20)
            view = text
        } else {
            let field = TextField()
            field.font = .systemFont(ofSize: 20)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // long text must not widen the page
            view = field
        }
        view.backgroundColor = .secondarySystemBackground
        view.accessibilityIdentifier = multiline ? "text" : "field"
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    private final class TextView: UITextView {
        private lazy var keyboard = hostedKeyboard()
        override var inputViewController: UIInputViewController? { keyboard }
    }

    private final class TextField: UITextField {
        private lazy var keyboard = hostedKeyboard()
        override var inputViewController: UIInputViewController? { keyboard }
    }
}
#endif
