import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var trial = ""
    @FocusState private var trialFocused: Bool

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            List {
                Section {
                    KeyboardPreview(settings: model.settings)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    if model.keyboardSeen {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("键盘已启用")
                                Text("完全访问已开启").font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    } else if model.keyboardAdded {
                        NavigationLink {
                            SetupGuideView()
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("已添加月影输入法")
                                    Text("请开启「允许完全访问」以启用中文词库")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                            }
                        }
                    } else {
                        NavigationLink {
                            SetupGuideView()
                        } label: {
                            SettingsRow(title: "启用月影输入法", symbol: "keyboard.badge.ellipsis", color: .blue)
                        }
                    }
                    DeployStatusRow()
                }

                if model.keyboardSeen {
                    Section {
                        PasteAccessRow()
                    } footer: {
                        Text("iOS 总在询问「允许粘贴」？点这里打开系统设置，在「月影输入法」→「从其他 App 粘贴」中选「允许」。")
                    }
                }

                Section("设置") {
                    NavigationLink { AppearanceView() } label: {
                        SettingsRow(title: "外观与字体", symbol: "paintpalette.fill", color: .cyan)
                    }
                    NavigationLink { InputSettingsView() } label: {
                        SettingsRow(title: "输入", symbol: "character.cursor.ibeam", color: .green,
                                    detail: model.settings.input.defaultLayout == .t9 ? "九键" : "全键盘")
                    }
                    NavigationLink { KeyboardFeelView() } label: {
                        SettingsRow(title: "按键手感", symbol: "hand.tap.fill", color: .orange)
                    }
                    NavigationLink { AiView() } label: {
                        SettingsRow(title: "AI 翻译", symbol: "character.bubble.fill", color: .indigo,
                                    detail: model.ai.data.activeName)
                    }
                    NavigationLink { SyncView() } label: {
                        let peers = model.syncState.group.peers
                        SettingsRow(title: "设备互联", symbol: "arrow.triangle.2.circlepath", color: .teal,
                                    detail: peers.count > 1 ? "一组 \(peers.count + 1) 台" : peers.first.flatMap { model.syncState.group.label($0.id) } ?? "未添加")
                    }
                    NavigationLink { CloudView() } label: {
                        let clouds = model.cloud.accounts
                        SettingsRow(title: "网盘同步", symbol: "icloud.fill", color: .blue,
                                    detail: clouds.count > 1 ? "\(clouds.count) 个网盘" : clouds.first.map { CloudModel.name($0.kind) } ?? "未设置")
                    }
                    NavigationLink { DictionaryView() } label: {
                        SettingsRow(title: "词库与热词", symbol: "books.vertical.fill", color: .pink,
                                    detail: model.engineState.wordsVersion.isEmpty ? nil : model.engineState.wordsVersion)
                    }
                }

                Section {
                    TextField("在这里试试输入…", text: $trial, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($trialFocused)
                } header: {
                    Text("试一试")
                } footer: {
                    Text("点击输入框后，长按地球键或点击它切换到「月影输入法」。")
                }

                Section {
                    NavigationLink { AboutView() } label: {
                        SettingsRow(title: "关于", symbol: "info.circle.fill", color: .gray)
                    }
                }
            }
            .navigationTitle("月影输入法")
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(item: $model.pendingPairing) { link in
            PairingSheet(link: link)
        }
    }
}

/// Shows deployment progress or errors in one row.
struct DeployStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.deployState {
        case .deploying:
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.engineState.deployStamp > 0 ? "正在后台更新词库…" : "正在准备词库…")
                    Text(model.engineState.deployStamp > 0 ? "可以照常打字，完成后自动生效" : "第一次大约需要一分钟，请保持 App 打开")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("词库没有编译成功")
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("重试") { Task { await model.deploy(force: true) } }
                    .buttonStyle(.bordered)
            }
        case .idle:
            EmptyView()
        }
    }
}
