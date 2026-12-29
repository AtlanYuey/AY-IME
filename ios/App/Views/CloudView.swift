import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 网盘同步: the storages that are connected, any number of them, and what goes through them.
struct CloudView: View {
    @Environment(AppModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        let cloud = model.cloud
        Form {
            if cloud.accounts.isEmpty { intro } else {
                Section {
                    ForEach(cloud.accounts, id: \.slot) { account in
                        NavigationLink { CloudStatus(slot: account.slot) } label: { StorageRow(account: account) }
                    }
                } header: {
                    Text("已连接")
                } footer: {
                    Text("每个网盘里都有完整的一份，其中一个用不了时，其他的照常同步。")
                }
            }
            CloudChoices()
            CloudContents()
        }
        .navigationTitle("网盘同步")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.smooth, value: cloud.accounts.map(\.slot))
        .onChange(of: cloud.pending) { _, pending in isAsking = pending != nil }
        .sheet(isPresented: $isAsking, onDismiss: cloud.forgetPending) { CloudPasswordSheet() }
        .sensoryFeedback(.success, trigger: cloud.connected)
        .task {
            cloud.forgetProblem()
            cloud.syncConfig()
            while !Task.isCancelled {
                cloud.reload()
                cloud.carry()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var intro: some View {
        Section {
            VStack(spacing: 12) {
                CloudIcon(symbol: "icloud.fill", size: 68)
                Text("用网盘同步所有设备").font(.title3.bold())
                Text("设备不在同一个网络里、不同时开机也能同步。先加密再上传，网盘那边看不到内容。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
    }
}

private struct CloudIcon: View {
    let symbol: String
    var size = 38.0

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color.blue.gradient, in: .rect(cornerRadius: size / 4, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// One storage with how it is doing.
private struct StorageRow: View {
    @Environment(AppModel.self) private var model
    let account: CloudAccount
    var isLarge = false

    var body: some View {
        let cloud = model.cloud, memory = cloud.memory(account), isOn = !cloud.data.off.contains(account.slot)
        HStack(spacing: 13) {
            CloudIcon(symbol: CloudModel.symbol(account.kind), size: isLarge ? 46 : 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(CloudModel.name(account.kind)).font(isLarge ? .headline : .body)
                if let detail = CloudModel.detail(account) {
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if !isLarge, isOn, let problem = memory.problem {
                    Problem(code: problem)
                } else {
                    Text(state(memory, isOn)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func state(_ memory: CloudMemory, _ isOn: Bool) -> String {
        guard isOn else { return "已在这台设备上关闭" }
        guard memory.lastSync > 0 else { return "打开一次键盘就会开始同步词库" }
        let time = Date(timeIntervalSince1970: memory.lastSync / 1000)
        return (time.timeIntervalSinceNow > -60 ? "刚刚" : time.formatted(.relative(presentation: .named))) + "同步过 · \(memory.count) 个词"
    }
}

/// What goes through the storages. The same switches as between devices in one network.
private struct CloudContents: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var bindable = model
        Section {
            LabeledContent("个人词库", value: "始终同步")
            Toggle("输入法设置", isOn: $bindable.settings.sync.settings)
            Toggle("AI 翻译设置", isOn: $bindable.settings.sync.ai)
        } header: {
            Text("同步内容")
        } footer: {
            Text("外观、输入习惯、模糊音、按键手感，还有 AI 的服务、密钥和语言，在所有设备上保持一致，以最后一次修改为准。连着同一个网盘的设备会自动进入同一个设备组。")
        }
    }
}

private struct Problem: View {
    let code: String?

    var body: some View {
        if let code {
            Label(CloudModel.text(of: code), systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
        }
    }
}

// MARK: - connecting

private struct CloudChoices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webSession

    var body: some View {
        let cloud = model.cloud, isFirst = cloud.accounts.isEmpty
        Section {
            if !cloud.accounts.contains(where: { $0.kind == "icloud" }) {
                choice("icloud", "用这台设备登录的 Apple 账号") { Task { _ = await cloud.connect(CloudAccount("icloud")) } }
            }
            choice("gdrive", "登录一次，只能看到输入法自己的文件") { Task { _ = await cloud.signInToGoogle(webSession) } }
            NavigationLink { WebDavForm() } label: { label("webdav", "坚果云、Nextcloud、群晖等") }
        } header: {
            Text(isFirst ? "选择网盘" : "再连一个")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Problem(code: cloud.problem)
                Text("可以同时连几个。只需在一台设备上设置，组里的其他设备会自动接上。")
            }
        }
        .disabled(cloud.working != nil)
    }

    private func choice(_ kind: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                label(kind, detail)
                Spacer()
                if model.cloud.working == kind { ProgressView() }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func label(_ kind: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: CloudModel.symbol(kind), color: .blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(CloudModel.name(kind))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WebDavForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var user = ""
    @State private var pass = ""
    @FocusState private var focus: Int?

    var body: some View {
        let cloud = model.cloud
        Form {
            Section {
                TextField("https://…", text: $url).keyboardType(.URL).textContentType(.URL).focused($focus, equals: 0)
                    .accessibilityIdentifier("cloudUrl")
                TextField("用户名", text: $user).keyboardType(.emailAddress).textContentType(.username).focused($focus, equals: 1)
                    .accessibilityIdentifier("cloudUser")
                SecureField("密码", text: $pass).textContentType(.password).focused($focus, equals: 2)
                    .accessibilityIdentifier("cloudPass")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Problem(code: cloud.problem)
                    Text("会在里面建一个名为 AY-IME 的文件夹。")
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit { if let now = focus, now < 2 { focus = now + 1 } else { connect() } }

            Section {
                Button("填入坚果云的地址") {
                    url = "https://dav.jianguoyun.com/dav/"
                    focus = 1
                }
            } footer: {
                Text("坚果云要用单独的应用密码：登录坚果云网页版，在「账户信息 → 安全选项 → 第三方应用管理」里添加一个应用，把生成的密码填到上面。")
            }
        }
        .navigationTitle("WebDAV")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if cloud.working != nil { ProgressView() } else {
                    Button("连接", action: connect).disabled(url.isEmpty || user.isEmpty || pass.isEmpty)
                }
            }
        }
        .onAppear { cloud.forgetProblem() }
        .onChange(of: cloud.connected) { dismiss() }
        .onChange(of: cloud.pending) { _, pending in if pending != nil { dismiss() } }
    }

    private func connect() {
        guard !url.isEmpty, !user.isEmpty, !pass.isEmpty else { return }
        focus = nil
        var account = CloudAccount("webdav")
        (account.url, account.user, account.pass) = (url, user, pass)
        Task { _ = await model.cloud.connect(account) }
    }
}

/// Other devices use the storage already, and this one does not know their password.
private struct CloudPasswordSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmsAgain = false

    var body: some View {
        let cloud = model.cloud
        NavigationStack {
            Form {
                Section {
                    TextField("XXXXX-XXXXX-XXXXX-XXXXX", text: $password)
                        .font(.body.monospaced())
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("cloudPassword")
                        .onSubmit(enter)
                } header: {
                    Text("同步密码")
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Problem(code: cloud.problem)
                        Text("你的其他设备已经在用这个网盘了。同步密码在那台设备的「网盘同步」里，点进这个网盘就能看到。先让两台设备进同一个组，就不用输入。")
                    }
                }
                Section {
                    Button("忘记密码，重新开始", role: .destructive) { confirmsAgain = true }
                        .confirmationDialog("清空网盘里的内容？", isPresented: $confirmsAgain, titleVisibility: .visible) {
                            Button("清空并重新开始", role: .destructive) { Task { if await cloud.startAgain() { dismiss() } } }
                        } message: {
                            Text("各台设备上的词和设置不受影响。其他设备之后要输入新的同步密码。")
                        }
                }
            }
            .disabled(cloud.working != nil)
            .navigationTitle("输入同步密码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if cloud.working != nil { ProgressView() } else { Button("继续", action: enter).disabled(password.isEmpty) }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func enter() {
        Task { if await model.cloud.enter(password: password) { dismiss() } }
    }
}

// MARK: - connected

private struct CloudStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsOff = false
    @State private var didCopy = false
    let slot: String

    var body: some View {
        Form {
            if let account = model.cloud.data[slot], !account.deleted { content(account) }
        }
        .navigationTitle(CloudModel.name(model.cloud.data[slot]?.kind ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.cloud.accounts.contains { $0.slot == slot }) { _, isThere in if !isThere { dismiss() } }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                model.cloud.reload()
            }
        }
    }

    @ViewBuilder private func content(_ account: CloudAccount) -> some View {
        let cloud = model.cloud, memory = cloud.memory(account), isOn = !cloud.data.off.contains(slot)
        Section {
            StorageRow(account: account, isLarge: true)
            Toggle("在这台设备上同步", isOn: Binding(get: { isOn }, set: { cloud.setOn($0, slot) }))
            if isOn { Problem(code: memory.problem) }
        } footer: {
            Text("弹出键盘时取来其他设备的新词，打字停下来时把自己的发出去。键盘需要开启「完全访问」。"
                 + (memory.viaApp ? "\n\niOS 不让键盘直接使用 iCloud，所以由本 App 转交：打开 App 时才会真正上传和下载。" : ""))
        }

        Section {
            let devices = memory.devices.values.sorted { $0.time > $1.time }
            ForEach(Array(devices.enumerated()), id: \.offset) { _, device in
                LabeledContent(device.name.isEmpty ? "未命名" : device.name,
                               value: Date(timeIntervalSince1970: device.time / 1000).formatted(.relative(presentation: .named)))
            }
            if devices.isEmpty { Text("还没有其他设备连上这个网盘").foregroundStyle(.secondary) }
            if !memory.strangers.isEmpty {
                Label("有设备用的是另一个同步密码，读不到它的内容。请在那台设备上输入下面这个。", systemImage: "key.slash.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
        } header: {
            Text("其他设备")
        }

        Section {
            Button {
                copy(CloudPassword.shown(account.password))
            } label: {
                HStack {
                    Text(CloudPassword.shown(account.password)).font(.callout.monospaced()).foregroundStyle(.primary)
                        .minimumScaleFactor(0.7).lineLimit(1)
                    Spacer()
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace))
                }
            }
            .accessibilityLabel("复制同步密码")
            .sensoryFeedback(.success, trigger: didCopy) { _, new in new }
        } header: {
            Text("同步密码")
        } footer: {
            Text("组里的设备会自动拿到。组外的设备连接同一个网盘时，要输入它。没有它，谁都打不开网盘里的内容。")
        }

        Section {
            Button("断开网盘", role: .destructive) { confirmsOff = true }
                .confirmationDialog("断开这个网盘？", isPresented: $confirmsOff, titleVisibility: .visible) {
                    Button("断开", role: .destructive) { cloud.disconnect(slot) }
                } message: {
                    Text("组里的其他设备也会断开它。网盘里的文件和各台设备上的词都会留着。只想在这台设备上停用，请关闭上面的开关。")
                }
        }
    }

    /// Neither the keyboard's list nor the other devices take it over.
    private func copy(_ password: String) {
        UIPasteboard.general.setItems([[UTType.plainText.identifier: password, "org.nspasteboard.ConcealedType": password]],
                                      options: [.expirationDate: Date(timeIntervalSinceNow: 300)])
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}
