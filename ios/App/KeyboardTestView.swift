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
            if model.engineState.deployStamp > 0, model.deployState != .deploying {
                TestField(multiline: true).frame(height: 150)
                TestField(multiline: false).frame(height: 40)
            }
            Spacer()
        }
        .padding()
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
        private lazy var keyboard = KeyboardViewController()
        override var inputViewController: UIInputViewController? { keyboard }
    }

    private final class TextField: UITextField {
        private lazy var keyboard = KeyboardViewController()
        override var inputViewController: UIInputViewController? { keyboard }
    }
}
#endif
