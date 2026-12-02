import SwiftUI

struct SetupGuideView: View {
    @Environment(\.openURL) private var openURL

    private let steps: [(String, String)] = [
        ("gear", "点击下方按钮，打开「设置」里的月影输入法页面"),
        ("keyboard", "进入「键盘」"),
        ("switch.2", "打开「月影输入法」"),
        ("lock.open", "打开「允许完全访问」"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(index + 1)")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color.accentColor.gradient, in: .circle)
                        Text(step.1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                        Image(systemName: step.0)
                            .foregroundStyle(.secondary)
                            .padding(.top, 4)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("打开设置")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section("为什么需要完全访问") {
                Label("读取词库、设置与导入的字体（与 App 共享）", systemImage: "folder")
                Label("按键震动与按键音", systemImage: "waveform")
                Label("月影输入法不联网上传你输入的任何内容；完全访问仅用于以上功能。",
                      systemImage: "hand.raised")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("启用键盘")
        .navigationBarTitleDisplayMode(.inline)
    }
}
