import SwiftUI
import UIKit

/// AI 翻译: the language, the services and a place to try them.
struct AiView: View {
    @Environment(AppModel.self) private var model
    @State private var adding = false
    @State private var editing: AiService?
    @State private var trial = ""
    @State private var answer: Answer?
    @State private var working = false

    private enum Answer: Equatable { case ok(String), failed(String) }

    static let demo = TranslateContent(language: "英语", source: "周末一起去看展吗？",
                                       translation: "Want to go to the exhibition together this weekend?", phase: .ready)

    var body: some View {
        let data = model.ai.data
        Form {
            Section {
                KeyboardPreview(settings: model.settings, showToolbar: true, translation: Self.demo)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } footer: {
                Text("点键盘上方的「译」开始翻译：正常打字，停一下译文就会出现，按回车上屏译文，点上面的原文则上屏原文。密码框里不会翻译。")
            }

            Section {
                NavigationLink {
                    AiLanguageView()
                } label: {
                    LabeledContent("翻译成", value: AiCatalog.shared.languageName(data.prefs.target))
                }
            }

            Section {
                ForEach(data.visible) { service in
                    AiServiceRow(provider: AiCatalog.shared.provider(service.provider), title: service.name,
                                 detail: service.model.isEmpty ? "还没有选择模型" : service.model,
                                 selected: data.activeID == service.id,
                                 onUse: { model.ai.use(service.id) }, onEdit: { editing = service })
                }
                if data.account {
                    AiServiceRow(provider: AiCatalog.shared.provider("openAI"), title: "ChatGPT",
                                 detail: "通过「\(model.syncState.group.peers.first(where: \.account)?.member.shown ?? "电脑")」使用你的 ChatGPT 套餐",
                                 selected: data.activeID == AiData.chatGPT,
                                 onUse: { model.ai.use(AiData.chatGPT) }, onEdit: nil)
                }
                Button {
                    adding = true
                } label: {
                    Label("添加服务", systemImage: "plus")
                }
            } header: {
                Text("服务")
            } footer: {
                Text(footer(data))
            }

            if data.activeID != nil {
                Section("试一试") {
                    TextField("输入要翻译的文字…", text: $trial, axis: .vertical)
                        .lineLimit(1...4)
                    switch answer {
                    case .ok(let text)?: Text(text).textSelection(.enabled)
                    case .failed(let text)?: Text(text).font(.footnote).foregroundStyle(.orange)
                    case nil: EmptyView()
                    }
                    Button {
                        Task { await translate() }
                    } label: {
                        HStack {
                            Text("用「\(data.activeName)」翻译")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(working || trial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationTitle("AI 翻译")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $adding) { AiProviderPicker() }
        .sheet(item: $editing) { service in
            NavigationStack {
                AiServiceEditor(provider: AiCatalog.shared.provider(service.provider), existing: service) { editing = nil }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { editing = nil } }
                    }
            }
        }
        .task {
            model.reconnect()
        }
    }

    private func footer(_ data: AiData) -> String {
        var text = "密钥保存在这台设备的钥匙串里，翻译时只发给对应的服务。"
        let sync = model.settings.sync
        if model.syncState.group.isEmpty {
            text += "在「设备互联」里添加其他设备后，服务、密钥和语言会自动保持一致，还能使用电脑上登录的 ChatGPT 账号。"
        } else if !sync.enabled || !sync.ai {
            text += "「设备互联」里关闭了 AI 翻译，设置只在这台设备上生效。"
        } else if !data.account {
            text += "设置会和其他设备自动保持一致。在电脑版的「AI 翻译」里登录 ChatGPT 后，这里也能直接使用。"
        } else {
            text += "设置会和其他设备自动保持一致。"
        }
        return text
    }

    private func translate() async {
        working = true
        defer { working = false }
        let text = trial.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            answer = .ok(try await AiTranslator.translate(text))
        } catch {
            answer = .failed(AiServiceEditor.describe(error))
        }
    }
}

private struct AiServiceRow: View {
    let provider: AiCatalog.Provider
    let title: String
    let detail: String
    let selected: Bool
    let onUse: () -> Void
    let onEdit: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onUse) {
                HStack(spacing: 12) {
                    AiIcon(provider: provider)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).foregroundStyle(Color.primary)
                        Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    if selected {
                        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let onEdit {
                Button(action: onEdit) { Image(systemName: "info.circle").font(.system(size: 20)) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("编辑「\(title)」")
            }
        }
    }
}

struct AiIcon: View {
    let provider: AiCatalog.Provider

    private var image: UIImage? {
        guard let name = provider.icon,
              let path = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "icons") else { return nil }
        return UIImage(contentsOfFile: path)
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(5)
                    .frame(width: 32, height: 32)
                    .background(.white)
            } else {
                Text(provider.name.prefix(1)).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.gray.gradient)
            }
        }
        .clipShape(.rect(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.black.opacity(0.1), lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

private struct AiLanguageView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(AiCatalog.shared.languages) { language in
            Button {
                model.ai.setTarget(language.id)
                dismiss()
            } label: {
                HStack {
                    Text(language.name).foregroundStyle(Color.primary)
                    Spacer()
                    if model.ai.data.prefs.target == language.id {
                        Image(systemName: "checkmark").fontWeight(.semibold)
                    }
                }
            }
        }
        .navigationTitle("翻译成")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every provider of the catalog, searchable by name.
private struct AiProviderPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private func found(in group: String) -> [AiCatalog.Provider] {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        return AiCatalog.shared.providers.filter { p in
            p.group == group && (words.isEmpty || "\(p.name) \(p.id) \(p.search ?? "")".lowercased().contains(words))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(AiCatalog.shared.groups) { group in
                    let providers = found(in: group.id)
                    if !providers.isEmpty {
                        Section(group.id == "local" ? "电脑上的模型" : group.name) {
                            ForEach(providers) { provider in
                                NavigationLink {
                                    AiServiceEditor(provider: provider, existing: nil) { dismiss() }
                                } label: {
                                    HStack(spacing: 12) {
                                        AiIcon(provider: provider)
                                        Text(provider.name)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if AiCatalog.shared.groups.allSatisfy({ found(in: $0.id).isEmpty }) {
                    ContentUnavailableView("没有找到", systemImage: "magnifyingglass",
                                           description: Text("可以选「自定义」，填写任何兼容 OpenAI 的接口地址。"))
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索服务商")
            .navigationTitle("添加服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}

/// Address, key and model of one service. Saving tries it with a short sentence.
struct AiServiceEditor: View {
    let provider: AiCatalog.Provider
    let existing: AiService?
    let onDone: () -> Void

    @Environment(AppModel.self) private var model
    @State private var id = ""
    @State private var name = ""
    @State private var url = ""
    @State private var key = ""
    @State private var chosen = ""
    @State private var models: [String] = []
    @State private var choosing = false
    @State private var busy = false
    @State private var note: Note?
    @State private var confirmRemove = false

    private struct Note: Equatable {
        var text: String
        var good = false
        var bad = false
    }

    /// A saved key only goes to the host it was saved for.
    private var savedKey: String {
        guard let existing, AiURL.host(existing.url) == AiURL.host(AiURL.base(url)) else { return "" }
        return existing.key
    }
    private var currentKey: String {
        let typed = AiURL.cleanKey(key)
        return typed.isEmpty ? savedKey : typed
    }
    private var needsKey: Bool { provider.noKey != true && provider.id != "other" }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    AiIcon(provider: provider)
                    TextField("名称", text: $name)
                }
                if let intl = provider.intl {
                    Picker("地区", selection: Binding(get: { AiURL.base(url) == intl }, set: { url = $0 ? intl : provider.url })) {
                        Text("国内站").tag(false)
                        Text("国际站").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section {
                TextField("https://…/v1", text: $url)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("接口地址")
            } footer: {
                if AiURL.isLoopback(url) {
                    Text("这里的 127.0.0.1 指你的电脑。翻译时由配对的电脑代为调用，电脑要开着并在同一个局域网里。")
                }
            }

            Section("API Key") {
                SecureField(!savedKey.isEmpty ? "已保存，留空表示不改" : provider.noKey == true ? "不需要" : "粘贴 API Key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section("模型") {
                TextField("模型名称", text: $chosen)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("从列表里选…") { Task { await loadModels() } }
                    .disabled(busy || AiURL.isLoopback(url))
            }

            Section {
                Button {
                    Task { await save() }
                } label: {
                    HStack {
                        Text("保存并测试").fontWeight(.semibold)
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy)
                if let note {
                    Text(note.text)
                        .font(.footnote)
                        .foregroundStyle(note.bad ? Color.orange : note.good ? Color.green : Color.secondary)
                        .textSelection(.enabled)
                }
            }

            if existing != nil {
                Section {
                    Button("删除", role: .destructive) { confirmRemove = true }
                        .confirmationDialog("删除「\(name)」？", isPresented: $confirmRemove, titleVisibility: .visible) {
                            Button("删除", role: .destructive) {
                                model.ai.remove(id)
                                onDone()
                            }
                        } message: {
                            Text("你的其他设备上也会一起删除。")
                        }
                }
            }
        }
        .navigationTitle(existing == nil ? provider.name : "编辑服务")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(busy)
        .sheet(isPresented: $choosing) { AiModelList(models: models, chosen: $chosen) }
        .onAppear {
            guard id.isEmpty else { return }
            id = existing?.id ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            name = existing?.name ?? provider.name
            url = existing?.url ?? provider.url
            chosen = existing?.model ?? ""
        }
    }

    static func describe(_ error: Error) -> String {
        if let failure = error as? AiFailure, !failure.detail.isEmpty { return "\(failure.message)\n\(failure.detail)" }
        return error.localizedDescription
    }

    private func loadModels() async {
        let base = AiURL.base(url)
        guard !base.isEmpty else { note = Note(text: "请先填写接口地址", bad: true); return }
        busy = true
        defer { busy = false }
        note = Note(text: "正在获取模型列表…")
        do {
            models = try await AiClient.models(url: base, key: currentKey)
            if models.isEmpty {
                note = Note(text: "这个服务没有给出模型列表，请直接填写模型名称。", bad: true)
            } else {
                note = nil
                choosing = true
            }
        } catch {
            note = Note(text: "\(Self.describe(error))\n也可以直接填写模型名称。", bad: true)
        }
    }

    private func save() async {
        var service = AiService(id: id)
        service.provider = provider.id
        service.url = AiURL.base(url)
        service.model = chosen.trimmingCharacters(in: .whitespacesAndNewlines)
        service.key = currentKey
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        service.name = title.isEmpty ? provider.name : title
        if let problem = AiURL.problem(service.url) { note = Note(text: problem, bad: true); return }
        if service.key.isEmpty, needsKey { note = Note(text: "请填写 API Key", bad: true); return }
        if service.model.isEmpty { note = Note(text: "请选择或填写一个模型", bad: true); return }
        guard service.isValid else { note = Note(text: "内容太长", bad: true); return }

        busy = true
        defer { busy = false }
        model.ai.save(service)
        note = Note(text: "已保存，正在试着翻译一句话…")
        if AiURL.isLoopback(service.url) { await model.shareAi() }   // the computer has to know it first
        do {
            let text = try await AiTranslator.translate("你好，很高兴认识你！", service: service.id)
            note = Note(text: "可以用了：\(text)", good: true)
            model.ai.use(service.id)
            try? await Task.sleep(for: .milliseconds(1400))
            onDone()
        } catch {
            note = Note(text: "已保存，但还不能翻译：\(Self.describe(error))", bad: true)
        }
    }
}

private struct AiModelList: View {
    let models: [String]
    @Binding var chosen: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var found: [String] {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        return words.isEmpty ? models : models.filter { $0.lowercased().contains(words) }
    }

    var body: some View {
        NavigationStack {
            List(found, id: \.self) { id in
                Button {
                    chosen = id
                    dismiss()
                } label: {
                    HStack {
                        Text(id).foregroundStyle(Color.primary)
                        Spacer()
                        if id == chosen { Image(systemName: "checkmark").fontWeight(.semibold) }
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索模型")
            .navigationTitle("选择模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
        }
    }
}
