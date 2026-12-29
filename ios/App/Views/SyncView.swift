import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI
import UIKit

/// 设备互联: the devices of the group, what they share, and this device's name.
struct SyncView: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    @State private var confirmLeave = false

    var body: some View {
        @Bindable var bindable = model
        let sync = model.settings.sync
        let peers = model.syncState.group.peers
        Form {
            if peers.isEmpty {
                Section {
                    VStack(spacing: 14) {
                        PairingGraphic(phase: .ready)
                        Text("让你的设备连在一起").font(.title3.bold())
                        Text("在任何一台上复制，到其他设备上直接粘贴；自造词互相备份，AI 翻译共用一套设置。手机、平板和电脑进同一个组，每台只要加入一次，就和组里所有设备互联。内容只在局域网内加密传输。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            }

            Section {
                ForEach(peers) { peer in
                    NavigationLink { DeviceView(id: peer.id) } label: { DeviceRow(peer: peer) }
                }
                Button { isAdding = true } label: { Label("添加设备", systemImage: "plus") }
            } header: {
                if !peers.isEmpty { Text("设备组 · \(peers.count + 1) 台") }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if !peers.isEmpty, !model.syncState.group.me.isActive {
                        Label("这台设备已被移出设备组。要重新加入，请扫描组里任意一台的二维码。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    Text(peers.isEmpty ? "设备要在同一个局域网里。连着同一个网盘的设备会自动进组，不用扫码。"
                         : "组里每台设备都直接相连，哪台不在都不影响。新设备只要扫一次组里任意一台的码，就和所有设备互联，不用一台一台配对。")
                }
            }

            if !peers.isEmpty {
                Section {
                    Toggle("局域网同步", isOn: $bindable.settings.sync.enabled)
                    Group {
                        Toggle("剪贴板", isOn: $bindable.settings.sync.clipboard)
                        if sync.clipboard { Toggle("自动发送这台设备复制的文字", isOn: $bindable.settings.sync.sendCopies) }
                        Toggle("个人词库", isOn: $bindable.settings.sync.dictionary)
                        Toggle("AI 翻译设置", isOn: $bindable.settings.sync.ai)
                        Toggle("输入法设置", isOn: $bindable.settings.sync.settings)
                    }
                    .disabled(!sync.enabled)
                } header: {
                    Text("同步内容")
                } footer: {
                    Text("iOS 不允许 App 在后台联网，所以键盘弹出或打开本 App 时才会同步。键盘需要开启「完全访问」。")
                }

                if sync.enabled && sync.clipboard { clipboard(sync) }
                if sync.enabled && sync.dictionary { words }
            }

            Section {
                DeviceNameField(member: model.syncState.group.me, automatic: DeviceModel.name)
                if !peers.isEmpty {
                    Button("离开设备组", role: .destructive) { confirmLeave = true }
                        .disabled(model.isLeaving)
                        .confirmationDialog("这台设备不再与其他设备同步？", isPresented: $confirmLeave, titleVisibility: .visible) {
                            Button("离开设备组", role: .destructive) { Task { await model.leaveGroup() } }
                        } message: {
                            Text("其他设备之间仍然互联。已经合并进来的词不会被删除。")
                        }
                }
            } header: {
                Text("这台设备")
            } footer: {
                Text(peers.isEmpty ? "其他设备会看到这个名称。" : "所有设备都会看到这个名称。离开后，已经同步过来的词语仍留在这台设备上。")
            }
        }
        .navigationTitle("设备互联")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.smooth, value: peers.map(\.id))
        .sheet(isPresented: $isAdding) { AddDeviceSheet() }
        .task {
            model.reconnect()
        }
        .refreshable { model.reconnect() }
    }

    private func clipboard(_ sync: AYSettings.Sync) -> some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发到所有设备")
                    if let message = model.clipboardMessage {
                        Text(message).font(.footnote).foregroundStyle(.secondary).transition(.opacity)
                    }
                }
                Spacer()
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.first ?? ""
                    Task { @MainActor in model.sendClipboard(text) }
                }
                .buttonBorderShape(.capsule)
                .labelStyle(.titleAndIcon)
            }
            .animation(.smooth, value: model.clipboardMessage)
            if sync.sendCopies, let url = URL(string: UIApplication.openSettingsURLString) {
                Link("设置粘贴权限", destination: url)
            }
        } header: {
            Text("剪贴板")
        } footer: {
            Text("在其他设备上复制的文字会出现在键盘候选栏，点一下就输入；长按输入框选「粘贴」也是它。"
                 + (sync.sendCopies ? "\n\niOS 会在键盘读取剪贴板时询问是否允许粘贴。想不再询问，请在「设置粘贴权限」→「从其他 App 粘贴」中选「允许」。" : ""))
        }
    }

    private var words: some View {
        Section {
            LabeledContent("上次互相备份", value: relative(model.syncState.lastDictSync) ?? "尚未进行")
            if let own = model.syncState.ownWords { LabeledContent("这台设备", value: "\(own) 个词") }
            if let error = model.syncState.lastDictError {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            }
            Button(model.syncState.dictSyncRequested ? "已安排，下次打开键盘时进行" : "尽快备份一次") { model.requestDictionarySync() }
                .disabled(model.syncState.dictSyncRequested)
        } header: {
            Text("个人词库")
        } footer: {
            Text("自造词和常用词在每台设备上都存一份，互相合并、不会覆盖。打开键盘时，每 30 分钟自动进行一次。换设备或重装后，进组一次就能找回。")
        }
    }
}

private func relative(_ time: Double) -> String? {
    time > 0 ? Date(timeIntervalSince1970: time).formatted(.relative(presentation: .named)) : nil
}

extension Member {
    var symbol: String { kind == "pc" ? "desktopcomputer" : kind == "pad" ? "ipad" : "iphone" }
}

private struct DeviceRow: View {
    @Environment(AppModel.self) private var model
    let peer: Peer
    var isLarge = false

    var body: some View {
        let state = model.deviceStatus[peer.id]
        HStack(spacing: 13) {
            Image(systemName: peer.member.symbol)
                .font(.system(size: isLarge ? 22 : 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: isLarge ? 46 : 38, height: isLarge ? 46 : 38)
                .background(Color.teal.gradient, in: .rect(cornerRadius: isLarge ? 11 : 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(model.syncState.group.label(peer.id) ?? peer.member.shown).font(isLarge ? .headline : .body)
                HStack(spacing: 6) {
                    if state == .connecting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(state == .online ? .green : peer.refused ? .orange : Color(.tertiaryLabel)).frame(width: 7, height: 7)
                    }
                    Text(text(state)).font(.footnote).foregroundStyle(.secondary).lineLimit(isLarge ? 4 : 2)
                }
                .animation(.smooth, value: state)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func text(_ state: SyncNode.Status?) -> String {
        switch state {
        case .online: return "已连接"
        case .connecting: return "正在连接…"
        case .offline(let why) where isLarge || peer.refused: return why
        default:
            if let time = relative(peer.lastSeen) { return "不在线 · 上次连接 \(time)" }
            return peer.member.isComputer ? "不在线" : "不在线，在它上面打开键盘就会连上"
        }
    }
}

/// The name that a person gives a device; without one it goes by what it calls itself.
private struct DeviceNameField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var isFocused: Bool
    @State private var text = ""
    let member: Member
    let automatic: String

    var body: some View {
        HStack {
            Text("名称")
            TextField(automatic.isEmpty ? member.shown : automatic, text: $text)
                .multilineTextAlignment(.trailing)
                .submitLabel(.done)
                .focused($isFocused)
                .accessibilityIdentifier("deviceName")
                .onSubmit(commit)
            if isFocused, !text.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
            }
        }
        .onAppear { text = member.given }
        .onChange(of: member.given) { if !isFocused { text = member.given } }
        .onChange(of: isFocused) { if !isFocused { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != member.given { model.rename(member.id, name) }
    }
}

private struct DeviceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false
    let id: String

    var body: some View {
        Form {
            if let peer = model.syncState.group[id], peer.member.isActive {
                Section {
                    DeviceRow(peer: peer, isLarge: true)
                    DeviceNameField(member: peer.member, automatic: peer.member.name)
                    Button { model.reconnect() } label: { Label("重新连接", systemImage: "antenna.radiowaves.left.and.right") }
                        .disabled(model.deviceStatus[id] == .online || model.deviceStatus[id] == .connecting)
                } footer: {
                    Text("改名后，你的所有设备上都会显示新名称。")
                }
                Section {
                    if let words = peer.words { LabeledContent("个人词库", value: "\(words) 个词") }
                    if let time = relative(peer.lastDict) { LabeledContent("上次互相备份", value: time) }
                    if peer.account { LabeledContent("ChatGPT", value: "已登录，可供翻译使用") }
                }
                Section {
                    Button("移除这台设备", role: .destructive) { confirmRemove = true }
                        .confirmationDialog("移除「\(model.syncState.group.label(id) ?? peer.member.shown)」？", isPresented: $confirmRemove, titleVisibility: .visible) {
                            Button("移除", role: .destructive) {
                                model.remove(peer)
                                dismiss()
                            }
                        } message: {
                            Text("组里所有设备都会与它断开，要重新扫码才能再加入。"
                                 + (model.cloud.accounts.isEmpty ? "" : "它如果连着你的网盘，网盘同步不受影响，要在它上面断开。"))
                        }
                }
            }
        }
        .navigationTitle("设备")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - adding

/// Scan the code of the other device, or show one here.
private struct AddDeviceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var showsOwn = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("方式", selection: $showsOwn) {
                    Text("添加电脑").tag(false)
                    Text("添加手机或平板").tag(true)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if showsOwn {
                    Section {
                        code
                    } footer: {
                        Text("在新的 iPhone 或 iPad 上安装月影输入法，用「相机」扫描，点击弹出的链接。有几台就依次扫，每台只扫一次，就和组里所有设备互联。")
                    }
                } else {
                    Section {
                        StepRow(number: 1, text: "在电脑上打开「月影输入法 设置」→「同步」，打开局域网同步。")
                        StepRow(number: 2, text: "点击「添加设备」，屏幕上会出现二维码。")
                        StepRow(number: 3, text: "用这台设备的「相机」扫描，点击弹出的链接，两边的设备就并成一个组。")
                    } footer: {
                        Text("每台电脑只扫一次，用哪台手机扫都行，扫完就和组里所有设备互联。电脑同时连着几个网络也没关系，会自己找到能用的那个。")
                    }
                }
            }
            .navigationTitle("添加设备")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .animation(.smooth, value: showsOwn)
            .animation(.smooth, value: model.joined)
        }
        .onChange(of: showsOwn) { _, own in own ? model.showCode() : model.hideCode() }
        .onDisappear { model.hideCode() }
        .task(id: model.ownCodeEnds) {   // a new one when it is over
            guard let end = model.ownCodeEnds else { return }
            try? await Task.sleep(for: .seconds(max(1, end.timeIntervalSinceNow)))
            if !Task.isCancelled { model.renewCode() }
        }
    }

    private var code: some View {
        VStack(spacing: 16) {
            Group {
                if let url = model.ownCode, let image = QRCode.image(url.absoluteString) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                        .padding(12).background(.white, in: .rect(cornerRadius: 16, style: .continuous))
                        .accessibilityLabel("配对二维码")
                } else {
                    ProgressView()
                }
            }
            .frame(width: 220, height: 220)
            if model.joined.isEmpty {
                Text(model.syncState.deviceName).font(.headline)
            } else {
                Label("\(model.joined.joined(separator: "、")) 已进组", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(.green)
                Text("还有设备就接着扫，没有就点「完成」。").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .sensoryFeedback(.success, trigger: model.joined) { old, new in new.count > old.count }
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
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

/// Two devices and how they get on, for the sync page and the pairing sheet.
struct PairingGraphic: View {
    let phase: AppModel.PairingPhase
    var other = "desktopcomputer"

    var body: some View {
        HStack(spacing: 16) {
            badge(DeviceModel.kind == "pad" ? "ipad" : "iphone")
            Image(systemName: middleSymbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(middleColor)
                .frame(width: 36)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.pulse, isActive: phase == .working)
            badge(other)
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
                PairingGraphic(phase: phase, other: link.kind == "pc" ? "desktopcomputer" : link.kind == "pad" ? "ipad" : "iphone")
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
        case .ready: "与「\(link.name)」进同一个组"
        case .working: "正在加入…"
        case .done: "已进组"
        case .needsPermission: "需要本地网络权限"
        case .failed: "没有连上"
        }
    }

    private func message(_ phase: AppModel.PairingPhase) -> String {
        switch phase {
        case .ready:
            return "组里的设备共用剪贴板、自造词、输入法设置和 AI 翻译。只要这一次，就和组里所有设备互联。数据只在局域网内加密传输。"
        case .working:
            let count = link.addresses.count
            return (count > 1 ? "正在它连接的 \(count) 个网络里寻找。\n" : "")
                + "如果出现「查找并连接本地网络上的设备」提示，请选择「允许」。"
        case .done:
            let labels = model.syncState.group.labels
            let names = model.syncState.group.peers.compactMap { labels[$0.id] }
            return (names.count > 1 ? "现在和\(names.joined(separator: "、"))互联。" : "")
                + "在其他设备上复制的文字，会出现在这里的键盘候选栏；这里复制的，那边也能直接粘贴。"
        case .needsPermission:
            return "请在「设置」→「隐私与安全性」→「本地网络」中打开月影输入法，然后回来重试。"
        case .failed(let error):
            return error
        }
    }

    private func primaryTitle(_ phase: AppModel.PairingPhase) -> String {
        switch phase {
        case .ready, .working: "加入"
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
        return peerID + "/" + digest
    }
}
