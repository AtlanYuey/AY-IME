#if DEBUG
import SwiftUI
import UIKit

/// The real keyboard inside the app, for the tests in the simulator, which does not let a test
/// switch to a third-party keyboard. Open with the launch argument `-keyboardTest`. Debug builds
/// only: release builds do not contain the sources of the keyboard (see project.yml).
struct KeyboardTestView: View {
    @Environment(AppModel.self) private var model

    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-keyboardTest") }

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
            TouchLog().frame(height: 20)
            Spacer()
        }
        .padding()
        .preferredColorScheme(model.settings.appearance.theme == .dark ? .dark : .light)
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
    return keyboard
}

/// What the system reports about the fingers on the keyboard: a test plays them, and this tells
/// whether they arrive the way they were meant.
private struct TouchLog: UIViewRepresentable {
    @MainActor static let label = UILabel()

    func makeUIView(context: Context) -> UILabel {
        Self.label.accessibilityIdentifier = "touches"
        Self.label.font = .systemFont(ofSize: 8)
        return Self.label
    }

    func updateUIView(_ view: UILabel, context: Context) {}
}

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
        TouchLog.label.text = text
        TouchLog.label.accessibilityLabel = text
        let all = event.touches(for: self) ?? []
        if all.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) { state = .failed }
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
