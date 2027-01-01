import SwiftUI
import UIKit

/// Coloured rounded-square icon, as used in the Settings app.
struct SettingsIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: .rect(cornerRadius: 7, style: .continuous))
    }
}

struct SettingsRow: View {
    let title: String
    let symbol: String
    let color: Color
    var detail: String?

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: symbol, color: color)
            Text(title)
            Spacer()
            if let detail {
                Text(detail).foregroundStyle(.secondary)
            }
        }
    }
}

/// Live keyboard preview that follows the current settings.
struct KeyboardPreview: View {
    let settings: AYSettings
    var layout: AYSettings.Layout? = nil
    var showToolbar = false
    var translation: TranslateContent?
    @Environment(\.colorScheme) private var colorScheme

    private var style: KeyboardStyle {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        return KeyboardStyle.make(settings: settings, traits: traits, keyboardAppearance: nil)
    }

    var body: some View {
        let style = self.style
        let barH = CandidateBar.preferredHeight(style: style, showPinyin: settings.appearance.showPinyin)
        PreviewRepresentable(settings: settings, style: style,
                             layout: layout ?? settings.input.defaultLayout,
                             showToolbar: showToolbar, translation: translation)
            .frame(height: barH + style.keysHeight(isLandscape: false)
                + (translation == nil ? 0 : TranslateStrip.height(isLandscape: false)))
            .background(Color(style.previewBackground))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .animation(.smooth(duration: 0.25), value: settings.keyboard.heightScale)
            .accessibilityLabel("键盘预览")
    }
}

private struct PreviewRepresentable: UIViewRepresentable {
    let settings: AYSettings
    let style: KeyboardStyle
    let layout: AYSettings.Layout
    let showToolbar: Bool
    let translation: TranslateContent?

    static let demo = RimeSnapshot(
        preedit: "yue ying",
        input: "yueying",
        candidates: ["月影", "月影输入法", "越影", "月", "越", "约", "悦", "阅", "乐"].enumerated().map {
            RimeCandidateItem(index: $0.offset, text: $0.element, comment: "")
        },
        highlighted: 0)

    private func context() -> LayoutContext {
        var c = LayoutContext()
        c.t9 = layout == .t9
        c.bottomRow = settings.keyboard.bottomRow
        c.returnTitle = showToolbar ? "换行" : "确认"
        return c
    }

    func makeUIView(context: Context) -> KeyboardRootView {
        let view = KeyboardRootView(style: style, layout: KeyboardLayouts.make(self.context()))
        let feedback = KeyFeedback()
        feedback.configure(settings.keyboard, fullAccess: true)
        context.coordinator.feedback = feedback
        view.keys.onKeyDown = { model in feedback.keyDown(model) }
        apply(to: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: KeyboardRootView, context: Context) {
        apply(to: view, coordinator: context.coordinator)
    }

    private func apply(to view: KeyboardRootView, coordinator: Coordinator) {
        view.update(style: style, layout: KeyboardLayouts.make(self.context()), showPinyin: settings.appearance.showPinyin)
        view.keys.calloutsEnabled = settings.keyboard.keyPopup
        view.bar.toolbarAlignment = settings.keyboard.toolbarAlignment
        view.bar.setToolbar(t9: layout == .t9, traditional: settings.input.traditional, translating: translation != nil,
                            editing: false, clipboardOpen: false, message: nil)
        view.setTranslating(translation != nil, animated: false)
        if let translation { view.strip.update(content: translation) }
        coordinator.feedback?.configure(settings.keyboard, fullAccess: true)
        view.keys.sideList.setItems(showToolbar ? T9Pinyin.idlePunctuation : T9Pinyin.choices(forDigits: "98"))
        view.update(snapshot: showToolbar ? RimeSnapshot() : Self.demo)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var feedback: KeyFeedback?
    }
}

extension PasteAccess {
    /// 设置 → 月影输入法, where 从其他 App 粘贴 is. The simulator stays at the first page of Settings with every link,
    /// also with Apple's own, so links to the page below could not be tried and are not used.
    @MainActor
    static func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        visited = true
        Task {
            // Called from the keyboard, the app may still be on its way to the front, and iOS refuses.
            for _ in 0..<30 where UIApplication.shared.applicationState != .active {
                try? await Task.sleep(for: .milliseconds(100))
            }
            await UIApplication.shared.open(url)
        }
    }
}

struct PasteAccessRow: View {
    var body: some View {
        Button { PasteAccess.openSettings() } label: {
            HStack {
                SettingsRow(title: "粘贴权限", symbol: "doc.on.clipboard.fill", color: .purple)
                Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
    }
}
