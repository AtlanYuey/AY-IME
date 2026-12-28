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
    return keyboard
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
