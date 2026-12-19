import SwiftUI

/// 安全页：复杂信息收在这里，只给状态灯和两个动作。
struct SafetyView: View {
    @EnvironmentObject private var store: GlassStore

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("安全").font(.system(size: 28, weight: .heavy))

                    statusRow(title: "通道状态",
                              detail: store.channelHealthy ? "可以读写目标 App 配置" : "当前不可用，检查系统版本",
                              ok: store.channelHealthy)
                    statusRow(title: "原始配置备份",
                              detail: "每个 App 第一次开启前自动备份",
                              ok: true)
                    statusRow(title: "还原",
                              detail: "关掉开关即恢复到第一次修改前",
                              ok: true)

                    VStack(alignment: .leading, spacing: 8) {
                        Label("操作前请完全退出目标 App", systemImage: "hand.raised.fill")
                            .font(.headline)
                        Text("目标 App 还在后台时改配置，旧配置会被写回，开关看起来就像没生效。卸载本工具前，先把开关全部关掉还原。")
                            .font(.subheadline).opacity(0.85)
                    }
                    .padding(16)
                    .glassCard()

                    Text("本工具依赖系统漏洞改写其他 App 的本地配置，系统升级后可能失效；修改可能触发目标 App 风控，重要账号请谨慎。")
                        .font(.footnote).opacity(0.7)
                }
                .padding(20)
                .padding(.bottom, 24)
            }
        }
        .foregroundStyle(.white)
    }

    private func statusRow(title: String, detail: String, ok: Bool) -> some View {
        HStack(spacing: 12) {
            Circle().fill(ok ? Color.green : Color.red)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).opacity(0.8)
            }
            Spacer()
        }
        .padding(16)
        .glassCard()
    }
}
