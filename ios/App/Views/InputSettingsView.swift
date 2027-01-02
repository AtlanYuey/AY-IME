import SwiftUI
import UIKit

struct InputSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("默认布局", selection: $model.settings.input.defaultLayout) {
                    Text("全键盘（26 键）").tag(AYSettings.Layout.qwerty)
                    Text("九宫格（9 键）").tag(AYSettings.Layout.t9)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("键盘布局")
            } footer: {
                Text("键盘里也可以随时点击候选栏左侧的按钮切换。")
            }

            Section {
                Toggle("空格键选择第一个候选", isOn: $model.settings.input.spaceSelectsFirst)
                Toggle("繁体输出", isOn: $model.settings.input.traditional)
                Toggle("联想下一个词", isOn: Binding(
                    get: { model.settings.input.nextWords },
                    set: { on in
                        model.settings.input.nextWords = on
                        if !on { try? FileManager.default.removeItem(at: AppGroup.nextWordsURL) }
                    }))
                Toggle("成对输入符号", isOn: $model.settings.input.pairSymbols)
                Toggle("理解前文", isOn: $model.settings.input.sense)
                Toggle("拼音纠错", isOn: $model.settings.input.fixTypos)
                Toggle("推荐表情和颜表情", isOn: $model.settings.input.faces)
            } footer: {
                Text("关闭空格选词后，空格会直接上屏输入的拼音字母。繁体输出也可在键盘工具栏随时切换。\n联想会记住你常连着输入的词，只保存在这台手机上，关闭时一并删除。\n成对输入时，按一下「《」就出现「《》」，光标停在中间；再按「》」会跳到后面。\n理解前文：先读完光标前的整段话再挑字，例如「我们在海边钓了很多」后面打 yu 会先给「鱼」。由手机里的小模型完成，不联网，适用于 iPhone 11 及更新的机型。\(senseTime)\n拼音纠错：按到了旁边的键，或者漏了、多了、打反了字母，也能认出来，例如 nijao → 你好。\n打「哈哈」「无语」这类词时，候选里会带上 😂 和 (≧▽≦)。")
            }

            Section {
                Toggle("自动排版", isOn: $model.settings.input.typeset)
            } header: {
                Text("排版")
            } footer: {
                Text("中文与英文、数字之间自动加空格，例如「我有 3 辆汽车」「买了 iPhone 手机」。数字与单位之间也加，例如「30 kg」；°、℃ 和 % 前面不加。\n连打三个句号会变成「……」，省略号和破折号「——」自动补全，逗号、句号前面多余的空格会去掉。\n不想要的空格，把光标点到它后面删掉，那个位置就不会再加。密码、网址、邮箱和搜索框里不处理。")
            }

            Section {
                fuzzy("z = zh", \.zh_z)
                fuzzy("c = ch", \.ch_c)
                fuzzy("s = sh", \.sh_s)
                fuzzy("n = l", \.n_l)
                fuzzy("f = h", \.f_h)
                fuzzy("r = l", \.r_l)
                fuzzy("an = ang", \.an_ang)
                fuzzy("en = eng", \.en_eng)
                fuzzy("in = ing", \.in_ing)
            } header: {
                Text("模糊音")
            } footer: {
                Text("适用于全键盘拼音。修改后几秒内自动生效，不影响打字。")
            }
        }
        .navigationTitle("输入")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// How long the model needs on this phone, once it has been used.
    private var senseTime: String {
        let time = UserDefaults(suiteName: AppGroup.identifier)?.double(forKey: AppGroup.senseTimeKey) ?? 0
        return time > 0 ? "这台手机上每次约需 \(max(1, Int(time.rounded()))) 毫秒。" : ""
    }

    private func fuzzy(_ title: String, _ key: WritableKeyPath<AYSettings.Fuzzy, Bool>) -> some View {
        Toggle(title, isOn: Binding(
            get: { model.settings.input.fuzzy[keyPath: key] },
            set: { model.settings.input.fuzzy[keyPath: key] = $0 }))
            .fontDesign(.monospaced)
    }
}

struct KeyboardFeelView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                KeyboardPreview(settings: model.settings, showToolbar: true)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } footer: {
                Text("可以直接点击预览里的按键感受震动和按键音，并实时预览工具栏按钮位置。")
            }

            Section {
                Toggle("震动反馈", isOn: $model.settings.keyboard.haptics)
                if model.settings.keyboard.haptics {
                    Picker("震动强度", selection: $model.settings.keyboard.hapticStrength) {
                        Text("轻").tag(AYSettings.HapticStrength.light)
                        Text("中").tag(AYSettings.HapticStrength.medium)
                        Text("清脆").tag(AYSettings.HapticStrength.rigid)
                    }
                    .pickerStyle(.segmented)
                }
                Toggle("按键音", isOn: $model.settings.keyboard.sound)
                Toggle("按键放大预览", isOn: $model.settings.keyboard.keyPopup)
            } footer: {
                Text("震动需要开启「完全访问」。按键音会跟随手机的静音开关。")
            }

            Section {
                Toggle("智能触控范围", isOn: $model.settings.keyboard.smartKeys)
            } footer: {
                Text("根据已经输入的字母，可能性大的按键触控范围变大，可能性小的变小，按在两个键之间时更少出错。按键的外观不变，按在按键中间永远是这个键。")
            }

            Section {
                Picker("工具栏按钮", selection: $model.settings.keyboard.toolbarAlignment) {
                    Text("靠左").tag(AYSettings.ToolbarAlignment.leading)
                    Text("居中").tag(AYSettings.ToolbarAlignment.center)
                    Text("靠右").tag(AYSettings.ToolbarAlignment.trailing)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("工具栏按钮")
            } footer: {
                Text("键盘顶部的圆形按钮（九键切换、繁、剪贴板、编辑）的摆放位置。最左边的月影图标点一下就能打开这个 App。")
            }

            Section {
                Picker("底排按键", selection: $model.settings.keyboard.bottomRow) {
                    Text("123 在左").tag(AYSettings.BottomRow.numbers)
                    Text("符号在左").tag(AYSettings.BottomRow.symbols)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("底排按键")
            } footer: {
                Text(model.settings.keyboard.bottomRow == .numbers
                     ? "123｜，｜空格｜中英｜换行。上下滑动逗号键输入句号。"
                     : "符号｜中英｜，｜空格｜。｜123｜换行。")
            }

            Section("键盘高度") {
                VStack {
                    Slider(value: $model.settings.keyboard.heightScale, in: 0.85...1.25, step: 0.05) {
                        Text("键盘高度")
                    } minimumValueLabel: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                    } maximumValueLabel: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    Text("\(Int((model.settings.keyboard.heightScale * 100).rounded()))%")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .animation(.default, value: model.settings.keyboard.haptics)
        .navigationTitle("按键手感")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DictionaryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("自动更新词库", isOn: $model.settings.hotwords.autoUpdate)
                LabeledContent("词库版本", value: model.engineState.wordsVersion.isEmpty ? "—" : model.engineState.wordsVersion)
                LabeledContent("上次检查", value: Self.format(model.engineState.hotwordsCheckedAt))
                Button {
                    Task { await model.updateHotwords(userInitiated: true) }
                } label: {
                    HStack {
                        Text("立即检查更新")
                        Spacer()
                        if model.isUpdatingHotwords { ProgressView() }
                    }
                }
                .disabled(model.isUpdatingHotwords)
                if let message = model.hotwordMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("热词与主题词库")
            } footer: {
                Text("热词每天更新，二次元游戏、剑网三等主题词库随上游更新。都在后台自动下载并生效，不需要重新安装。来源：搜狗细胞词库和人工整理。")
            }

            Section {
                LabeledContent("万象拼音", value: DataInstaller.wanxiangVersion.isEmpty ? "—" : DataInstaller.wanxiangVersion)
                LabeledContent("上次更新", value: Self.format(model.engineState.deployStamp))
                DeployStatusRow()
                Button {
                    Task { await model.deploy(force: true) }
                } label: {
                    Text("重建词库")
                }
                .disabled(model.deployState == .deploying)
            } header: {
                Text("词库")
            } footer: {
                Text("基础词库由万象拼音提供（CC BY 4.0），它新增、修改和删除的词会自动跟上。词库出现异常时才需要重建。")
            }
        }
        .navigationTitle("词库与热词")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func format(_ time: Double) -> String {
        guard time > 0 else { return "—" }
        return Date(timeIntervalSince1970: time).formatted(.relative(presentation: .named))
    }
}

struct AboutView: View {
    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(v) (\(b))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    AppIconBadge()
                        .frame(width: 76, height: 76)
                    Text("月影输入法").font(.title2.weight(.semibold))
                    Text("AY-IME \(version)").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }
            Section {
                NavigationLink("开源许可") { LegalTextView(title: "开源许可", resource: "THIRD_PARTY_NOTICES") }
                NavigationLink("字体许可证") { LegalTextView(title: "SIL OFL 1.1", resource: "AtlanYueySans-OFL") }
                NavigationLink("AI 服务目录许可证") { LegalTextView(title: "Apache 2.0", resource: "AI-Catalog-LICENSE") }
                NavigationLink("小模型许可证") { LegalTextView(title: "Apache 2.0、MIT", resource: "Sense-LICENSE") }
                NavigationLink("MIT 许可证") { LegalTextView(title: "MIT 许可证", resource: "LICENSE") }
                Link(destination: URL(string: "https://github.com/AtlanYuey/AY-IME")!) {
                    LabeledContent("源代码", value: "GitHub")
                }
            } footer: {
                Text("由 librime 与万象拼音驱动。")
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The app icon, light or dark like the one on the Home Screen.
private struct AppIconBadge: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: 17, style: .continuous)
            .fill(scheme == .dark ? Color(red: 0.063, green: 0.106, blue: 0.18) : .white)
            .overlay(AppMarkView(dark: scheme == .dark))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

private struct AppMarkView: UIViewRepresentable {
    var dark: Bool

    func makeUIView(context: Context) -> AppMark {
        let view = AppMark()
        view.shape = .large
        return view
    }

    func updateUIView(_ view: AppMark, context: Context) {
        view.tint = dark ? UIColor(red: 0.231, green: 0.608, blue: 1, alpha: 1) : UIColor(red: 0.09, green: 0.47, blue: 1, alpha: 1)
        view.ringTint = dark ? UIColor(red: 0.91, green: 0.949, blue: 1, alpha: 1) : UIColor(red: 0.059, green: 0.165, blue: 0.322, alpha: 1)
    }
}

struct LegalTextView: View {
    let title: String
    let resource: String

    private var text: String {
        for ext in ["md", "txt", ""] {
            if let url = Bundle.main.url(forResource: resource, withExtension: ext.isEmpty ? nil : ext),
               let s = try? String(contentsOf: url, encoding: .utf8) { return s }
        }
        return "未找到 \(resource)"
    }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
