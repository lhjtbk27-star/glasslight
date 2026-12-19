import SwiftUI

/// 安全页：参考 Loon 配置页——大标题、分区标题、
/// 白色分组卡、彩色图标方块 + 标题 + 状态。
struct SafetyView: View {
    @EnvironmentObject private var store: GlassStore

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("设置").font(.system(size: 34, weight: .heavy))

                    section("状态") {
                        row(icon: "antenna.radiowaves.left.and.right", color: .green,
                            title: "通道状态",
                            value: store.channelHealthy ? "正常" : "异常",
                            valueColor: store.channelHealthy ? .green : .red)
                        divider
                        row(icon: "iphone", color: .blue,
                            title: "系统版本", value: "已适配")
                    }

                    section("备份") {
                        row(icon: "externaldrive.fill", color: .orange,
                            title: "原始配置备份", value: "自动")
                        divider
                        row(icon: "arrow.uturn.backward", color: .purple,
                            title: "还原", value: "关开关即还原")
                    }

                    section("须知") {
                        row(icon: "hand.raised.fill", color: .pink,
                            title: "操作前完全退出目标 App", value: nil)
                        divider
                        row(icon: "trash.fill", color: .gray,
                            title: "卸载前先全部关掉还原", value: nil)
                    }

                    section("关于") {
                        row(icon: "sparkles", color: .cyan,
                            title: "大玻璃 BigGlass", value: "v1.0")
                        divider
                        row(icon: "heart.fill", color: .red,
                            title: "开源致谢", value: "GPL-3.0")
                    }

                    Text("核心模块基于开源项目 GlassForSlabs、LiquidGlassHelper 与 hotd0g（GPL-3.0），界面与品牌为本项目原创。免费开源，禁止倒卖与付费代装。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Text("目标 App 还在后台时改配置，旧配置会被写回，开关看起来就像没生效。本工具依赖系统漏洞改写其他 App 的本地配置，系统升级后可能失效；修改可能触发目标 App 风控，重要账号请谨慎。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .padding(.bottom, 24)
            }
        }
    }

    private func section<Content: View>(_ title: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .padding(.vertical, 6)
                .glassCard()
        }
    }

    private var divider: some View {
        Divider().padding(.leading, 66)
    }

    private func row(icon: String, color: Color, title: String,
                     value: String?, valueColor: Color = .secondary) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(color.gradient,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(title).font(.body)
            Spacer()
            if let value {
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(valueColor)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.gray.opacity(0.25), in: Circle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
