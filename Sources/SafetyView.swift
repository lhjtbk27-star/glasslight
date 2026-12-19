import SwiftUI

/// 安全页：参考 Loon 配置页——大标题、分区标题、
/// 白色分组卡、彩色图标方块 + 标题 + 状态。
struct SafetyView: View {
    @EnvironmentObject private var store: GlassStore
    @State private var expanded: String?

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("设置").font(.system(size: 34, weight: .heavy))

                    section("状态") {
                        row(icon: "antenna.radiowaves.left.and.right", color: .green,
                            title: "通道状态", detail: "点亮开关要走的系统通道。显示“正常”才能操作；显示“异常”时先重启手机再试，仍异常多半是系统升级把通道堵上了。",
                            value: store.channelHealthy ? "正常" : "异常",
                            valueColor: store.channelHealthy ? .green : .red)
                        divider
                        row(icon: "iphone", color: .blue,
                            title: "系统版本", detail: "当前系统在已验证范围内。升级系统前请先确认新版本仍可用，漏洞被修补后本工具可能整体失效。", value: "已适配")
                    }

                    section("备份") {
                        row(icon: "externaldrive.fill", color: .orange,
                            title: "原始配置备份", detail: "第一次点亮某个 App 前，会自动备份它原本的配置，关掉开关时按备份还原，不用手动操作。", value: "自动")
                        divider
                        row(icon: "arrow.uturn.backward", color: .purple,
                            title: "还原", detail: "在首页关掉某个 App 的开关，即按备份还原它的原始配置；批量关闭同理。", value: "关开关即还原")
                    }

                    section("须知") {
                        row(icon: "hand.raised.fill", color: .pink,
                            title: "操作前完全退出目标 App", detail: "目标 App 还在后台时改配置，旧配置会被写回，开关看起来就像没生效。操作前请从后台划掉目标 App。", value: nil)
                        divider
                        row(icon: "trash.fill", color: .gray,
                            title: "卸载前先全部关掉还原", detail: "直接卸载大玻璃不会自动还原已点亮的 App。卸载前请先一键关闭全部，确认还原后再卸载。", value: nil)
                    }

                    section("关于") {
                        row(icon: "sparkles", color: .cyan,
                            title: "大玻璃 BigGlass", detail: "给直板 iPhone 的液态玻璃开关。界面与品牌为本项目原创，免费开源，禁止倒卖与付费代装。", value: "v1.0")
                        divider
                        row(icon: "heart.fill", color: .red,
                            title: "开源致谢", detail: "核心模块基于开源项目 GlassForSlabs、LiquidGlassHelper 与 hotd0g，遵循 GPL-3.0。修改可能触发目标 App 风控，重要账号请谨慎。", value: "GPL-3.0")
                    }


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

    private func row(icon: String, color: Color, title: String, detail: String,
                     value: String?, valueColor: Color = .secondary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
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
                    .rotationEffect(.degrees(expanded == title ? 90 : 0))
            }
            if expanded == title {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 52)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.snappy(duration: 0.25)) {
                expanded = expanded == title ? nil : title
            }
        }
    }
}
