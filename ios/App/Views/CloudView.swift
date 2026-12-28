import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 网盘同步: where the personal dictionary is kept in the cloud, and who else has it.
struct CloudView: View {
    @Environment(AppModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        let cloud = model.cloud
        Form {
            if cloud.kind.isEmpty { CloudChoices() } else { CloudStatus() }
        }
        .navigationTitle("网盘同步")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.smooth, value: cloud.kind)
        .onChange(of: cloud.pending) { _, pending in isAsking = pending != nil }
        .sheet(isPresented: $isAsking, onDismiss: cloud.forgetPending) { CloudPasswordSheet() }
        .sensoryFeedback(.success, trigger: cloud.kind) { _, new in !new.isEmpty }
        .task {
            cloud.forgetProblem()
            while !Task.isCancelled {
                cloud.reload()
                cloud.carry()
                try? await Task.sleep(for: .seconds(3))
            }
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

// MARK: - not connected

private struct CloudChoices: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webSession

    var body: some View {
        let cloud = model.cloud
        Section {
            VStack(spacing: 12) {
                Image(systemName: "icloud.fill")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(Color.blue.gradient, in: .rect(cornerRadius: 17, style: .continuous))
                    .accessibilityHidden(true)
                Text("用网盘同步个人词库").font(.title3.bold())
                Text("设备不在同一个网络里、不同时开机也能同步。先加密再上传，网盘那边看不到内容。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        Section {
            choice("icloud", "用这台设备登录的 Apple 账号") { Task { _ = await cloud.connect(account("icloud")) } }
            choice("gdrive", "登录一次，只能看到输入法自己的文件") { Task { _ = await cloud.signInToGoogle(webSession) } }
            NavigationLink { WebDavForm() } label: { label("webdav", "坚果云、Nextcloud、群晖等") }
        } header: {
            Text("选择网盘")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Problem(code: cloud.problem)
                Text("只需在一台设备上设置，配对过的设备会自动接上同一个网盘。")
            }
        }
        .disabled(cloud.working != nil)
    }

    private func account(_ kind: String) -> CloudAccount {
        var account = CloudAccount()
        account.kind = kind
        return account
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
        .onChange(of: cloud.kind) { _, kind in if !kind.isEmpty { dismiss() } }
        .onChange(of: cloud.pending) { _, pending in if pending != nil { dismiss() } }
    }

    private func connect() {
        guard !url.isEmpty, !user.isEmpty, !pass.isEmpty else { return }
        focus = nil
        var account = CloudAccount()
        (account.kind, account.url, account.user, account.pass) = ("webdav", url, user, pass)
        Task { _ = await model.cloud.connect(account) }
    }
}

/// The storage has words already, and this device does not know their password.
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
                        Text("这个网盘里已经有你的词库了。同步密码在另一台设备的「网盘同步」里。先把两台设备配对，就不用输入。")
                    }
                }
                Section {
                    Button("忘记密码，重新开始", role: .destructive) { confirmsAgain = true }
                        .confirmationDialog("清空网盘里的词库？", isPresented: $confirmsAgain, titleVisibility: .visible) {
                            Button("清空并重新开始", role: .destructive) { Task { if await cloud.startAgain() { dismiss() } } }
                        } message: {
                            Text("各台设备上的词不受影响。其他设备之后要输入新的同步密码。")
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
    @State private var confirmsOff = false
    @State private var didCopy = false

    var body: some View {
        let cloud = model.cloud, data = cloud.data, memory = cloud.memory
        // Until the keyboard has been there, the memory is about an earlier storage.
        let isCurrent = memory.account == data.id + data.account.place
        Section {
            HStack(spacing: 13) {
                Image(systemName: CloudModel.symbol(cloud.kind))
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Color.blue.gradient, in: .rect(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(CloudModel.name(cloud.kind)).font(.headline)
                    if let detail = detail(data.account) { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Text(state(isCurrent ? memory : CloudMemory(), isOn: data.isOn)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
            .accessibilityElement(children: .combine)
            Toggle("在这台设备上同步", isOn: Binding(get: { data.isOn }, set: { cloud.setOn($0) }))
            if data.isOn, isCurrent { Problem(code: memory.problem) }
        } footer: {
            Text("弹出键盘时取来其他设备的新词，打字停下来时把自己的发出去。键盘需要开启「完全访问」。"
                 + (isCurrent && memory.viaApp ? "\n\niOS 不让键盘直接使用 iCloud，所以由本 App 转交：打开 App 时才会真正上传和下载。" : ""))
        }

        Section {
            let devices = isCurrent ? memory.devices.values.sorted { $0.time > $1.time } : []
            ForEach(Array(devices.enumerated()), id: \.offset) { _, device in
                LabeledContent(device.name.isEmpty ? "未命名" : device.name,
                               value: Date(timeIntervalSince1970: device.time / 1000).formatted(.relative(presentation: .named)))
            }
            if devices.isEmpty { Text("还没有其他设备连上这个网盘").foregroundStyle(.secondary) }
            if isCurrent, !memory.strangers.isEmpty {
                Label("有设备用的是另一个同步密码，读不到它的词。请在那台设备上输入下面这个。", systemImage: "key.slash.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }
        } header: {
            Text("其他设备")
        }

        Section {
            Button {
                copy(CloudPassword.shown(data.account.password))
            } label: {
                HStack {
                    Text(CloudPassword.shown(data.account.password)).font(.callout.monospaced()).foregroundStyle(.primary)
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
            Text("配对过的设备会自动拿到。没有配对的设备设置同一个网盘时，要输入它。没有它，谁都打不开网盘里的词库。")
        }

        Section {
            Button("断开网盘", role: .destructive) { confirmsOff = true }
                .confirmationDialog("断开这个网盘？", isPresented: $confirmsOff, titleVisibility: .visible) {
                    Button("断开", role: .destructive) { Task { await cloud.disconnect() } }
                } message: {
                    Text("配对过的设备也会一起断开。网盘里的文件和各台设备上的词都会留着。")
                }
        }
    }

    private func detail(_ account: CloudAccount) -> String? {
        switch account.kind {
        case "webdav": "\(AiURL.host(account.url) ?? account.url) · \(account.user)"
        case "gdrive": account.email.isEmpty ? nil : account.email
        default: nil
        }
    }

    private func state(_ memory: CloudMemory, isOn: Bool) -> String {
        guard isOn else { return "已在这台设备上关闭" }
        guard memory.lastSync > 0 else { return "打开一次键盘就会开始同步" }
        let time = Date(timeIntervalSince1970: memory.lastSync / 1000)
        return (time.timeIntervalSinceNow > -60 ? "刚刚" : time.formatted(.relative(presentation: .named))) + "同步过 · \(memory.count) 个词"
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
