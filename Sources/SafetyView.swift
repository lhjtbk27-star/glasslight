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
                            value: channelValue,
                            valueColor: channelColor)
                        divider
                        row(icon: "iphone", color: .blue,
                            title: "系统版本", detail: "当前系统在已验证范围内。升级系统前请先确认新版本仍可用，漏洞被修补后本工具可能整体失效。", value: "已适配")
                    }

                    section("备份") {
                        backupList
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
                            title: "大玻璃 BigGlass", detail: "给直板 iPhone 的液态玻璃开关。界面与品牌为本项目原创，核心基于 GPL-3.0 开源项目。免费开源，禁止倒卖与付费代装。", value: "v0.2.0")
                        divider
                        row(icon: "heart.fill", color: .red,
                            title: "开源致谢", detail: "核心模块基于开源项目 GlassForSlabs（含 IoSBosed、hotd0g、worse_query 及 WCLab 等上游），遵循 GPL-3.0，完整许可证与致谢见包内 LICENSE 与 OpenSourceNotice.txt。修改可能触发目标 App 风控，重要账号请谨慎。", value: "GPL-3.0")
                    }


                }
                .padding(20)
                .padding(.bottom, 24)
            }
        }
    }

    private var channelValue: String {
        switch store.channelState {
        case .unknown: return "未检查"
        case .ok: return "正常"
        case .bad: return "异常"
        }
    }

    private var channelColor: Color {
        switch store.channelState {
        case .unknown: return .secondary
        case .ok: return .green
        case .bad: return .red
        }
    }

    /// 备份是开关动作的一部分：开启时备份并锁定，关闭开关即还原解锁。
    /// 这里只如实展示本机确有备份的 App，还原走各 App 详情页的开关。
    private var backupList: some View {
        VStack(alignment: .leading, spacing: 0) {
            let backed = store.apps.filter { store.backupIDs.contains($0.id) }
            if backed.isEmpty {
                Text("暂无备份。开启某个 App 的液态玻璃时，会自动备份它的原始配置并锁定缓存；关闭开关即还原原始设置并解锁。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
            } else {
                ForEach(backed) { app in
                    HStack(spacing: 14) {
                        AppIconView(app: app, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.body)
                            Text(app.state == .on ? "已备份 · 缓存已锁定" : "已备份原始配置")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("关开关还原")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    if app.id != backed.last?.id { divider }
                }
            }
        }
        .onAppear { store.refreshBackups() }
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
