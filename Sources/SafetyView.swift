import SwiftUI
import UIKit

/// 设置页：大标题、分区标题、分组卡、彩色图标方块 + 标题 + 状态。
/// “沙盒”分区按核心真实模型：利用链选择、连接状态、前置自查。
struct SafetyView: View {
    @EnvironmentObject private var store: GlassStore
    @State private var expanded: String?

    var body: some View {
        NavigationStack {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section("沙盒") {
                        exploitChainRow
                        divider
                        sandboxStatusRow
                        divider
                        carrierRow
                        divider
                        voiceShortcutsRow
                        divider
                        systemVersionRow
                    }

                    section("须知") {
                        row(icon: "hand.raised.fill", color: .pink,
                            title: "操作前完全退出目标 App", detail: "目标 App 还在后台时改配置，旧配置会被写回，开关看起来就像没生效。操作前请从后台划掉目标 App。", value: nil)
                        divider
                        row(icon: "trash.fill", color: .gray,
                            title: "卸载前先全部关掉还原", detail: "直接卸载大玻璃不会自动还原已点亮的 App，备份也随之删除。每个 App 的备份在它自己的详情页里，卸载前请逐个还原或一键关闭全部，确认还原后再卸载。", value: nil)
                    }

                    section("关于") {
                        row(icon: "sparkles", color: .cyan,
                            title: "大玻璃 BigGlass", detail: "给直板 iPhone 的液态玻璃开关。界面与品牌为本项目原创，核心基于 GPL-3.0 开源项目。免费开源，禁止倒卖与付费代装。", value: "v0.4.2")
                        divider
                        row(icon: "heart.fill", color: .red,
                            title: "开源致谢", detail: "核心模块基于开源项目 GlassForSlabs（含 IoSBosed、hotd0g、worse_query 及 WCLab 等上游），遵循 GPL-3.0，完整许可证与致谢见包内 LICENSE 与 OpenSourceNotice.txt。修改可能触发目标 App 风控，重要账号请谨慎。", value: "GPL-3.0")
                    }
                }
                .padding(20)
                .padding(.bottom, 24)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        }
        .onAppear {
            if store.sandboxState == .unknown { store.probeSandbox() }
        }
    }

    // MARK: - 沙盒分区

    private var exploitChainRow: some View {
        expandableRow(icon: "link", color: .purple, title: "利用链",
                      value: store.preferWorseQuery ? "worse_query" : "hotd0g",
                      valueColor: .blue) {
            VStack(alignment: .leading, spacing: 10) {
                chainOption(prefer: false, name: "hotd0g 优先",
                            note: "默认。worse_query 作回退；需要 iCloud 云盘载体与 VoiceShortcuts 服务就绪。")
                chainOption(prefer: true, name: "仅 worse_query",
                            note: "降级模式。需要系统 ≤ iOS 27.3 beta 1，且签名含真实可用的 App Group。")
                Text("切换后授权缓存会清空，状态重置为未检测，请点下方“重新检测”。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func chainOption(prefer: Bool, name: String, note: String) -> some View {
        Button {
            store.setExploitChain(preferWorseQuery: prefer)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: store.preferWorseQuery == prefer
                      ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(store.preferWorseQuery == prefer ? Color.blue : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sandboxStatusRow: some View {
        expandableRow(icon: "antenna.radiowaves.left.and.right", color: .green,
                      title: "状态", value: sandboxValue, valueColor: sandboxColor) {
            VStack(alignment: .leading, spacing: 10) {
                Text(sandboxDetail)
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    store.probeSandbox()
                } label: {
                    Label(store.sandboxState == .probing ? "检测中…" : "重新检测",
                          systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(store.sandboxState == .probing)
            }
        }
    }

    private var sandboxValue: String {
        switch store.sandboxState {
        case .unknown: return "未检测"
        case .probing: return "检测中…"
        case .connected: return "已连接"
        case .disconnected: return "未连接"
        }
    }

    private var sandboxColor: Color {
        switch store.sandboxState {
        case .unknown, .probing: return .secondary
        case .connected: return .green
        case .disconnected: return .orange
        }
    }

    private var sandboxDetail: String {
        var parts: [String] = []
        if !store.sandboxProbeDetail.isEmpty { parts.append(store.sandboxProbeDetail) }
        if store.sandboxLastRoute != "none" {
            parts.append("最近成功通道：\(store.sandboxLastRoute)")
        }
        if parts.isEmpty {
            return "沙盒是开关进入目标 App 改配置的路。点“重新检测”实测当前利用链是否连通，可能耗时数秒。"
        }
        return parts.joined(separator: "\n")
    }

    private var carrierRow: some View {
        // 载体解析依赖 VoiceShortcuts；服务未响应时载体记为未检测（与上游自查一致）。
        let state: (String, Color) = {
            guard let xpc = store.sandboxPrereq.xpcOK else { return ("未检测", .secondary) }
            if !xpc { return ("未检测", .secondary) }
            return store.sandboxPrereq.carrierOK == true
                ? ("通过", .green) : ("未通过", .orange)
        }()
        return row(icon: "icloud.fill", color: .blue,
                   title: "iCloud 云盘载体",
                   detail: state.0 == "通过"
                       ? "com~apple~CloudDocs 书签载体可用，hotd0g 两条路由的前提满足。"
                       : "hotd0g 靠 iCloud 云盘书签载体进沙盒。请开启 iCloud 云盘（设置 → Apple 账户 → iCloud → iCloud 云盘），打开一次“文件”App 确认能看到 iCloud 云盘，再回来重新检测。",
                   value: state.0, valueColor: state.1)
    }

    private var voiceShortcutsRow: some View {
        let state: (String, Color) = {
            guard let xpc = store.sandboxPrereq.xpcOK else { return ("未检测", .secondary) }
            return xpc ? ("通过", .green) : ("未通过", .orange)
        }()
        let err = store.sandboxPrereq.error
        return row(icon: "waveform", color: .orange,
                   title: "VoiceShortcuts 服务",
                   detail: state.0 == "通过"
                       ? "服务可响应，hotd0g 授权链路就绪。"
                       : "服务未响应\(err.isEmpty ? "" : "（\(err)）")。稍候点“重新检测”，仍不行重启设备再试。",
                   value: state.0, valueColor: state.1)
    }

    private var systemVersionRow: some View {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        let connected = store.sandboxState == .connected
        let state: (String, Color, String) = {
            if os.majorVersion < 26 {
                return ("未通过", .orange, "低于 iOS 26.0，本工具无法运行。")
            }
            // hotd0g 标称支持 iOS 15.0–27.3；27.4 beta 实测漏洞仍未修复。
            // 沙盒已连接即是实测证明，不再按版本号误报未通过。
            if os.majorVersion == 27 && os.minorVersion == 4 {
                return connected
                    ? ("通过", .green,
                       "hotd0g 标称支持 iOS 15.0–27.3，iOS 27.4 beta 实测漏洞仍未修复；沙盒已连接，证明当前系统可用。")
                    : ("待确认", .orange,
                       "hotd0g 标称支持 iOS 15.0–27.3，iOS 27.4 beta 实测漏洞仍未修复。点上方“重新检测”，沙盒能连接即证明可用。")
            }
            if os.majorVersion > 27 || (os.majorVersion == 27 && os.minorVersion > 4) {
                return connected
                    ? ("通过", .green,
                       "高于已实测的 iOS 27.4 beta，但沙盒已连接，证明当前系统漏洞仍可用。")
                    : ("未通过", .orange,
                       "高于已实测的 iOS 27.4 beta，漏洞可能已被系统修补；若沙盒未连接，多半是这个原因。")
            }
            return ("通过", .green,
                    "在 hotd0g 标称范围（iOS 15.0–27.3）内，且满足本工具 iOS 26.0+ 要求；iOS 27.4 beta 亦实测可用。升级系统前请先确认新版本仍可用。")
        }()
        return row(icon: "iphone", color: .gray,
                   title: "系统版本",
                   detail: "\(version)。\(state.2)",
                   value: "\(version) · \(state.0)", valueColor: state.1)
    }

    // MARK: - 通用行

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
        expandableRow(icon: icon, color: color, title: title,
                      value: value, valueColor: valueColor) {
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func expandableRow<Detail: View>(
        icon: String, color: Color, title: String,
        value: String?, valueColor: Color = .secondary,
        @ViewBuilder detail: () -> Detail
    ) -> some View {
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
                    .animation(.easeInOut(duration: 0.15), value: expanded == title)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                expanded = expanded == title ? nil : title
            }
            if expanded == title {
                detail()
                    .padding(.leading, 52)
                    .padding(.top, 8)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
