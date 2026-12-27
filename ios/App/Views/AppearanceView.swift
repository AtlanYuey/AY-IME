import CoreText
import SwiftUI
import UniformTypeIdentifiers

struct AppearanceView: View {
    @Environment(AppModel.self) private var model

    private static let accents: [(value: String, name: String, color: Color)] = [
        ("system", "系统蓝色", .blue), ("#5AC8FA", "天蓝色", .cyan), ("#30B0C7", "青绿色", .teal),
        ("#34C759", "绿色", .green), ("#FF9500", "橙色", .orange), ("#FF3B30", "红色", .red),
        ("#8E8E93", "灰色", .gray),
    ]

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
                        ForEach(Self.accents, id: \.value) { item in
                            let selected = model.settings.appearance.accent == item.value
                            Button {
                                model.settings.appearance.accent = item.value
                            } label: {
                                Circle()
                                    .fill(item.color.gradient)
                                    .frame(width: 28, height: 28)
                                    .overlay {
                                        Circle().strokeBorder(.background, lineWidth: selected ? 3 : 0)
                                    }
                                    .overlay {
                                        Circle().strokeBorder(item.color, lineWidth: selected ? 1.5 : 0).padding(-3)
                                    }
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.name)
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
                    LabeledContent("字体", value: FontRegistry.title(of: model.settings.appearance.fontFamily))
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
                VStack(alignment: .leading) {
                    LabeledContent("粗细", value: "\(model.settings.appearance.fontWeight)")
                    Slider(value: Binding(get: { Double(model.settings.appearance.fontWeight) },
                                          set: { model.settings.appearance.fontWeight = Int($0) }),
                           in: 100...900, step: 10) {
                        Text("粗细")
                    } minimumValueLabel: {
                        Text("字").fontWeight(.ultraLight)
                    } maximumValueLabel: {
                        Text("字").fontWeight(.black)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("拼音显示在")
                    Picker("拼音显示在", selection: $model.settings.appearance.showPinyin) {
                        Text("候选栏").tag(true)
                        Text("输入框").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .padding(.vertical, 2)
            } header: {
                Text("候选")
            } footer: {
                Text("选「输入框」时，拼音像电脑上那样直接出现在正在输入的位置，候选栏只放候选词。长按候选栏中的自造词可删除该词条。")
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

    private struct FontEntry: Identifiable {
        let id: String
        let family: String
        let file: FontRegistry.ImportedFont
        let subtitle: String?
    }

    private var entries: [FontEntry] {
        model.importedFonts.flatMap { file in
            let names = file.families.isEmpty ? [file.fileName] : file.families
            let showSub = names.count > 1
            return names.map { fam in
                FontEntry(id: "\(file.fileName)::\(fam)", family: fam, file: file,
                          subtitle: showSub ? file.fileName : nil)
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                ForEach(BuiltInFont.allCases) { item in
                    fontRow(title: item.title, family: item.rawValue, subtitle: item.subtitle,
                            font: Font(FontRegistry.font(family: item.rawValue, size: 17, weight: 400) as CTFont))
                }
                fontRow(title: FontRegistry.title(of: FontRegistry.osFamily), family: FontRegistry.osFamily,
                        subtitle: nil, font: .body)
            } header: {
                Text("内置")
            }

            Section {
                ForEach(entries) { entry in
                    fontRow(title: entry.family, family: entry.family, subtitle: entry.subtitle,
                            font: .custom(entry.family, size: 17))
                }
                .onDelete { offsets in
                    let filesToDelete = Array(Set(offsets.map { entries[$0].file }))
                    for file in filesToDelete { model.removeFont(file) }
                }
                Button {
                    importing = true
                } label: {
                    Label("导入字体…", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("已导入")
            } footer: {
                Text("支持 TTF、OTF、TTC、OTC。导入后键盘候选会使用该字体；左滑可删除。")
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

    private func fontRow(title: String, family: String, subtitle: String?, font: Font) -> some View {
        Button {
            model.settings.appearance.fontFamily = family
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle).font(.caption2).foregroundStyle(.tertiary)
                    }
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
