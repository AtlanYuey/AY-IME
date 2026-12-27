import CryptoKit
import SwiftUI
import UIKit

/// 电脑同步: pairing status, what to sync, and quick actions.
struct SyncView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        @Bindable var bindable = model
        let sync = model.settings.sync
        Form {
            if let computer = model.syncState.computer {
                Section {
                    ComputerStatusRow(computer: computer, connection: model.syncConnection,
                                      lastContact: model.syncState.lastContact)
                    Button {
                        Task { await model.checkSyncConnection() }
                    } label: {
                        Label("检查连接", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(model.syncConnection == .checking)
                }

                Section {
                    Toggle("局域网同步", isOn: $bindable.settings.sync.enabled)
                    Toggle("剪贴板", isOn: $bindable.settings.sync.clipboard)
                        .disabled(!sync.enabled)
                    Toggle("个人词库", isOn: $bindable.settings.sync.dictionary)
                        .disabled(!sync.enabled)
                    Toggle("AI 翻译设置", isOn: $bindable.settings.sync.ai)
                        .disabled(!sync.enabled)
                } header: {
                    Text("同步内容")
                } footer: {
                    Text("只在局域网内加密传输，不经过任何服务器。键盘需要开启「完全访问」才能连接电脑。")
                }

                if sync.enabled && sync.clipboard {
                    Section {
                        SendClipboardRow()
                    } header: {
                        Text("剪贴板")
                    } footer: {
                        Text("点「粘贴」把这台设备上复制的文字发到电脑剪贴板。电脑上复制的文字，在键盘候选栏点击剪贴板按钮即可查看；刚复制的内容还会直接出现在候选栏。")
                    }
                }

                if sync.enabled && sync.dictionary {
                    Section {
                        LabeledContent("上次互相备份", value: lastMerge)
                        if let own = model.syncState.ownWords { LabeledContent("这台设备", value: "\(own) 个词") }
                        if let words = model.syncState.computerWords { LabeledContent(computer.name, value: "\(words) 个词") }
                        if let error = model.syncState.lastDictError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        Button(model.syncState.dictSyncRequested ? "已安排，下次打开键盘时进行" : "尽快备份一次") {
                            model.requestDictionarySync()
                        }
                        .disabled(model.syncState.dictSyncRequested)
                    } header: {
                        Text("个人词库")
                    } footer: {
                        Text("自造词和常用词在每台设备上都存一份，互相合并、不会覆盖。打开键盘时，每 30 分钟自动进行一次。换手机或重装后，与电脑配对一次就能找回。")
                    }
                }

                Section {
                    Button("解除配对", role: .destructive) { confirmForget = true }
                        .confirmationDialog("解除与「\(computer.name)」的配对？", isPresented: $confirmForget,
                                            titleVisibility: .visible) {
                            Button("解除配对", role: .destructive) { model.forgetComputer() }
                        } message: {
                            Text("已经合并进来的词不会被删除。之后也可以在电脑上移除这台设备。")
                        }
                }
            } else {
                UnpairedSections()
            }
        }
        .navigationTitle("电脑同步")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            model.reloadSyncState()
            await model.checkSyncConnection()
        }
    }

    private var lastMerge: String {
        let time = model.syncState.lastDictSync
        guard time > 0 else { return "尚未进行" }
        return Date(timeIntervalSince1970: time).formatted(.relative(presentation: .named))
    }
}

private struct SendClipboardRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("发送到电脑")
                if let message = model.clipboardMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            Spacer()
            PasteButton(payloadType: String.self) { strings in
                let text = strings.first ?? ""
                Task { @MainActor in await model.sendClipboard(text) }
            }
            .buttonBorderShape(.capsule)
            .labelStyle(.titleAndIcon)
        }
        .animation(.smooth, value: model.clipboardMessage)
    }
}

private struct ComputerStatusRow: View {
    let computer: PairedComputer
    let connection: AppModel.SyncConnection
    let lastContact: Double

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Color.teal.gradient, in: .rect(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(computer.name).font(.headline)
                HStack(spacing: 6) {
                    if connection == .checking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(dotColor).frame(width: 7, height: 7)
                    }
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                .animation(.smooth, value: connection)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var dotColor: Color {
        switch connection {
        case .online: .green
        case .offline: .orange
        default: Color(.tertiaryLabel)
        }
    }

    private var status: String {
        switch connection {
        case .checking: return "正在连接…"
        case .online: return "已连接"
        case .offline(let message): return message
        case .unknown:
            guard lastContact > 0 else { return "尚未连接" }
            return "上次连接 " + Date(timeIntervalSince1970: lastContact).formatted(.relative(presentation: .named))
        }
    }
}

private struct UnpairedSections: View {
    var body: some View {
        Section {
            VStack(spacing: 14) {
                PairingGraphic(phase: .ready)
                Text("与电脑同步").font(.title3.bold())
                Text("和 Windows 版月影输入法互传剪贴板、互相备份自造词、共用 AI 翻译。只在局域网内加密传输，不经过任何服务器。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }

        Section {
            StepRow(number: 1, text: "在电脑上打开「月影输入法 设置」→「同步」，打开局域网同步。")
            StepRow(number: 2, text: "点击「添加设备」，屏幕上会出现二维码。")
            StepRow(number: 3, text: "用这台设备的相机扫描二维码，点击弹出的链接完成配对。")
        } header: {
            Text("配对步骤")
        } footer: {
            Text("两台设备要在同一个局域网里。电脑同时连着几个网络也没关系，这台设备会自己找到能用的那个。")
        }
    }
}

private struct StepRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.teal, in: .circle)
            Text(text)
                .padding(.top, 1)
        }
        .padding(.vertical, 2)
    }
}

/// iPhone ⇄ computer illustration used on the sync page and the pairing sheet.
struct PairingGraphic: View {
    let phase: AppModel.PairingPhase

    var body: some View {
        HStack(spacing: 16) {
            badge(UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
            Image(systemName: middleSymbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(middleColor)
                .frame(width: 36)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: phase == .working)
            badge("desktopcomputer")
        }
        .animation(.smooth(duration: 0.35), value: phase)
        .accessibilityHidden(true)
    }

    private var middleSymbol: String {
        switch phase {
        case .done: "checkmark.circle.fill"
        case .needsPermission, .failed: "exclamationmark.circle.fill"
        default: "arrow.left.arrow.right"
        }
    }

    private var middleColor: Color {
        switch phase {
        case .done: .green
        case .needsPermission, .failed: .orange
        default: .secondary
        }
    }

    private func badge(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 30, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 68, height: 68)
            .background(Color.teal.gradient, in: .rect(cornerRadius: 17, style: .continuous))
    }
}

/// Confirms a pairing request that arrived through the QR code link.
struct PairingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let link: PairingLink

    var body: some View {
        let phase = model.pairingPhase
        ScrollView {
            VStack(spacing: 0) {
                PairingGraphic(phase: phase)
                    .padding(.top, 24)
                Text(title(phase))
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .padding(.top, 24)
                    .contentTransition(.opacity)
                Text(message(phase))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .contentTransition(.opacity)

                Button(action: primaryAction) {
                    ZStack {
                        Text(primaryTitle(phase)).opacity(phase == .working ? 0 : 1)
                        if phase == .working { ProgressView().tint(.white) }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .controlSize(.large)
                .tint(.teal)
                .disabled(phase == .working)
                .padding(.top, 28)

                Button(phase == .needsPermission ? "重试" : "取消") {
                    if phase == .needsPermission {
                        Task { await model.pair(link) }
                    } else {
                        dismiss()
                    }
                }
                .padding(.top, 14)
                .padding(.bottom, 16)
                .opacity(phase == .done || phase == .working ? 0 : 1)
                .disabled(phase == .done || phase == .working)
            }
            .padding(.horizontal, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .animation(.smooth(duration: 0.3), value: phase)
        .sensoryFeedback(.success, trigger: phase) { _, new in new == .done }
        .interactiveDismissDisabled(phase == .working)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
    }

    private func title(_ phase: AppModel.PairingPhase) -> String {
        switch phase {
        case .ready: "与「\(link.name)」配对"
        case .working: "正在配对…"
        case .done: "配对成功"
        case .needsPermission: "需要本地网络权限"
        case .failed: "配对失败"
        }
    }

    private func message(_ phase: AppModel.PairingPhase) -> String {
        switch phase {
        case .ready:
            var text = "配对后，这台设备可以和电脑互传剪贴板、合并自造词。数据只在局域网内加密传输。"
            if let old = model.syncState.computer, old.id != link.computerID {
                text += "\n将替换已配对的「\(old.name)」。"
            }
            return text
        case .working:
            let count = link.addresses.count
            return (count > 1 ? "正在电脑连接的 \(count) 个网络里寻找。\n" : "")
                + "如果出现「查找并连接本地网络上的设备」提示，请选择「允许」。"
        case .done:
            return "在键盘候选栏点击剪贴板按钮，就能看到电脑上复制的文字。"
        case .needsPermission:
            return "请在「设置」→「隐私与安全性」→「本地网络」中打开月影输入法，然后回来重试。"
        case .failed(let error):
            return error
        }
    }

    private func primaryTitle(_ phase: AppModel.PairingPhase) -> String {
        switch phase {
        case .ready, .working: "配对"
        case .done: "完成"
        case .needsPermission: "打开设置"
        case .failed: "重试"
        }
    }

    private func primaryAction() {
        switch model.pairingPhase {
        case .done:
            dismiss()
        case .needsPermission:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .ready, .failed:
            Task { await model.pair(link) }
        case .working:
            break
        }
    }
}

extension PairingLink: Identifiable {
    var id: String {
        let digest = SHA256.hash(data: secret).prefix(8).map { String(format: "%02x", $0) }.joined()
        return computerID + "/" + digest
    }
}
