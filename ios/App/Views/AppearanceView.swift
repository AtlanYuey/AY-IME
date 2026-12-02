import SwiftUI
import UniformTypeIdentifiers

struct AppearanceView: View {
    @Environment(AppModel.self) private var model

    private static let accents: [(String, Color)] = [
        ("system", .blue), ("#FF2D55", .pink), ("#AF52DE", .purple), ("#FF9500", .orange),
        ("#34C759", .green), ("#30B0C7", .teal), ("#8E8E93", .gray),
    ]
    private static let weights: [(Int, String)] = [(300, "细"), (400, "常规"), (500, "中等"), (600, "半粗"), (700, "粗")]

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                KeyboardPreview(settings: model.settings)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section("主题") {
                Picker("外观", selection: $model.settings.appearance.theme) {
                    Text("跟随系统").tag(AYSettings.Theme.system)
                    Text("浅色").tag(AYSettings.Theme.light)
                    Text("深色").tag(AYSettings.Theme.dark)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)

                VStack(alignment: .leading, spacing: 10) {
                    Text("强调色")
                    HStack(spacing: 0) {
                        ForEach(Self.accents, id: \.0) { value, color in
                            let selected = model.settings.appearance.accent == value
                            Button {
                                model.settings.appearance.accent = value
                            } label: {
                                Circle()
                                    .fill(color.gradient)
                                    .frame(width: 28, height: 28)
                                    .overlay {
                                        Circle().strokeBorder(.background, lineWidth: selected ? 3 : 0)
                                    }
                                    .overlay {
                                        Circle().strokeBorder(color, lineWidth: selected ? 1.5 : 0).padding(-3)
                                    }
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(value == "system" ? "系统蓝色" : value)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                NavigationLink {
                    FontPickerView()
                } label: {
                    LabeledContent("字体", value: model.settings.appearance.fontFamily == "system"
                                   ? "系统字体" : model.settings.appearance.fontFamily)
                }
                VStack(alignment: .leading) {
                    LabeledContent("字号", value: "\(Int(model.settings.appearance.fontSize)) pt")
                    Slider(value: $model.settings.appearance.fontSize, in: 14...30, step: 1) {
                        Text("字号")
                    } minimumValueLabel: {
                        Image(systemName: "textformat.size.smaller")
                    } maximumValueLabel: {
                        Image(systemName: "textformat.size.larger")
                    }
                }
                Picker("粗细", selection: $model.settings.appearance.fontWeight) {
                    ForEach(Self.weights, id: \.0) { Text($0.1).tag($0.0) }
                }
                Stepper(value: $model.settings.appearance.candidateCount, in: 3...6) {
                    LabeledContent("每页候选数", value: "\(model.settings.appearance.candidateCount)")
                }
                Toggle("候选栏上方显示拼音", isOn: $model.settings.appearance.showPinyin)
            } header: {
                Text("候选")
            } footer: {
                Text("每页候选数用于翻页与数字选词；修改后会自动重新部署。")
            }
        }
        .navigationTitle("外观与字体")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct FontPickerView: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    @State private var errorMessage: String?

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                fontRow(title: "系统字体", family: "system", font: .body)
            }

            Section {
                ForEach(model.importedFonts) { file in
                    ForEach(file.families, id: \.self) { family in
                        fontRow(title: family, family: family, font: .custom(family, size: 17))
                    }
                }
                .onDelete { offsets in
                    for i in offsets { model.removeFont(model.importedFonts[i]) }
                }
                Button {
                    importing = true
                } label: {
                    Label("导入字体…", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("已导入")
            } footer: {
                Text("支持 TTF、OTF、TTC。导入后键盘候选会使用该字体；左滑可删除。")
            }
        }
        .navigationTitle("字体")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                do {
                    var last: String?
                    for url in urls { last = try model.importFont(from: url).first ?? last }
                    if let last { model.settings.appearance.fontFamily = last }
                } catch {
                    errorMessage = error.localizedDescription
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .alert("无法导入字体", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func fontRow(title: String, family: String, font: Font) -> some View {
        Button {
            model.settings.appearance.fontFamily = family
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    Text("月影输入法 永和九年").font(font).foregroundStyle(.secondary)
                }
                Spacer()
                if model.settings.appearance.fontFamily == family {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
        }
    }
}
