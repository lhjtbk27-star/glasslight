import SwiftUI

/// 首页：融合 Loon 仪表盘布局——大品牌字 + 总开关、
/// 双渐变数据卡、分区标题 + 批量胶囊、白色模块卡网格。
struct HomeView: View {
    @EnvironmentObject private var store: GlassStore
    @State private var selected: Set<String> = []
    @State private var editing = false
    /// 小红书开启断网确认：首页开关与批量一键点亮都必须先过弹窗，不许联网裸写。
    private enum XHSConfirm { case single, batch }
    @State private var xhsConfirm: XHSConfirm = .single
    @State private var showXHSConfirm = false

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    private var operable: [GlassApp] { store.operable }

    /// 首页卡片开关：开小红书（含已被写回后重开）先弹断网确认；关闭/还原不弹窗。
    private func handleToggle(_ app: GlassApp) {
        if app.id == "xhs", app.state != .on {
            xhsConfirm = .single
            showXHSConfirm = true
        } else {
            store.toggle(app)
        }
    }

    var body: some View {
        NavigationStack {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    statCards
                    sectionHeader
                    if editing { batchBar }
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(store.apps) { app in
                            let card = AppCard(app: app,
                                    busy: store.busyIDs.contains(app.id),
                                    hasBackup: store.backupIDs.contains(app.id),
                                    editing: editing,
                                    selected: selected.contains(app.id),
                                    onSelect: {
                                        if selected.contains(app.id) { selected.remove(app.id) }
                                        else { selected.insert(app.id) }
                                    }) {
                                handleToggle(app)
                            }
                            NavigationLink(value: app.id) { card }
                                .buttonStyle(.plain)
                                .disabled(editing)
                        }
                    }
                }
                .padding(20)
                .padding(.bottom, 24)
            }
            .scrollEdgeEffectStyle(.hard, for: .top)
        }
        .alert(GlassApp.xhsConfirmTitle, isPresented: $showXHSConfirm) {
            Button("取消", role: .cancel) {}
            if xhsConfirm == .batch, selected.count > 1 {
                Button("跳过小红书，点亮其余") {
                    store.setAll(true, ids: selected.subtracting(["xhs"]))
                }
            }
            Button(xhsConfirm == .batch ? "已断网并退出，含小红书一起开启"
                                        : "已断网并退出，继续开启") {
                if xhsConfirm == .batch {
                    store.setAll(true, ids: selected)
                } else if let xhs = store.app(id: "xhs") {
                    store.setToggle(xhs, on: true)
                }
            }
        } message: {
            Text(xhsConfirm == .batch
                 ? "本次一键点亮包含小红书。\(GlassApp.xhsConfirmMessage)"
                 : GlassApp.xhsConfirmMessage)
        }
        .navigationTitle("大玻璃")
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(for: String.self) { id in
            ModuleDetailView(appID: id)
        }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("BIGGLASS")
                .font(.system(size: 36, weight: .heavy))
                .foregroundStyle(
                    LinearGradient(colors: [.cyan, .blue, .purple],
                                   startPoint: .leading, endPoint: .trailing))
            Label(channelText, systemImage: channelIcon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.cyan)
        }
    }

    private var channelText: String {
        switch store.sandboxState {
        case .unknown: return "沙盒未检测"
        case .probing: return "沙盒检测中"
        case .connected: return "沙盒已连接"
        case .disconnected: return "沙盒未连接"
        }
    }

    private var channelIcon: String {
        switch store.sandboxState {
        case .unknown, .probing: return "sparkles"
        case .connected: return "checkmark.circle.fill"
        case .disconnected: return "exclamationmark.circle.fill"
        }
    }

    private var statCards: some View {
        HStack(spacing: 12) {
            statCard(title: "已点亮", value: "\(store.litCount)",
                     icon: "sparkles",
                     colors: [Color(red: 0.16, green: 0.85, blue: 0.45),
                              Color(red: 0.10, green: 0.75, blue: 0.65)])
            statCard(title: "未点亮", value: "\(operable.count - store.litCount)",
                     icon: "moon.fill",
                     colors: [Color(red: 0.45, green: 0.40, blue: 0.98),
                              Color(red: 0.35, green: 0.55, blue: 0.98)])
        }
    }

    private func statCard(title: String, value: String, icon: String,
                          colors: [Color]) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline).opacity(0.9)
                Text(value)
                    .font(.system(size: 30, weight: .bold))
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: value)
            }
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 34, weight: .bold))
                .opacity(0.45)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// 分区行：平时是标题+批量；编辑时同一行变成全选状态，
    /// 不再额外弹出一根玻璃栏。全选是"选"的层级，
    /// 一键点亮/关闭是"做"的层级，分开两行。
    private var sectionHeader: some View {
        HStack {
            if editing {
                Button {
                    selected = selected.count == operable.count
                        ? [] : Set(operable.map(\.id))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selected.count == operable.count
                              ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.count == operable.count ? Color.blue : Color.gray.opacity(0.5))
                        Text(selected.isEmpty ? "全选" : "已选 \(selected.count)/\(operable.count)")
                            .foregroundStyle(.primary)
                    }
                    .font(.body.weight(.semibold))
                }
                .buttonStyle(.plain)
            } else {
                Text("应用").font(.system(size: 26, weight: .bold))
            }
            Spacer()
            Button(editing ? "完成" : "批量") {
                editing.toggle()
                if !editing { selected = [] }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(Color.blue.opacity(0.12), in: Capsule())
            .foregroundStyle(.blue)
        }
        .padding(.top, 4)
        .frame(height: 36)
    }

    /// 动作行：两个实心按钮，先选后做，没选时置灰。
    private var batchBar: some View {
        HStack(spacing: 12) {
            Button {
                // 批量包含小红书时同样先弹断网确认，确认后含小红书一起开启，
                // 也可在弹窗里选择跳过小红书只点亮其余。
                if selected.contains("xhs") {
                    xhsConfirm = .batch
                    showXHSConfirm = true
                } else {
                    store.setAll(true, ids: selected)
                }
            } label: {
                Label("一键点亮", systemImage: "sparkles")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(.white)
                    .background(selected.isEmpty ? Color.gray.opacity(0.35)
                                : Color(red: 0.13, green: 0.78, blue: 0.42),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .disabled(selected.isEmpty)
            Button {
                store.setAll(false, ids: selected)
            } label: {
                Label("一键关闭", systemImage: "moon.fill")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(selected.isEmpty ? Color.gray : Color.primary)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.gray.opacity(0.2)))
            }
            .disabled(selected.isEmpty)
        }
        .buttonStyle(.plain)
    }

}

struct AppCard: View {
    let app: GlassApp
    let busy: Bool
    let hasBackup: Bool
    let editing: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                AppIconView(app: app, size: 46)
                Spacer()
                if editing && app.isCoreConnected {
                    Button(action: onSelect) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? Color.blue : Color.gray.opacity(0.4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 10)
            Text(app.name).font(.headline)
            Text(app.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 14)
            HStack {
                statusLabel
                Spacer()
                if busy {
                    ProgressView()
                } else {
                    Toggle("", isOn: Binding(
                        get: { app.state == .on },
                        set: { _ in onToggle() }))
                        .labelsHidden()
                        .disabled(!app.isCoreConnected)
                }
            }
        }
        .padding(14)
        .glassCard()
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(editing && selected ? Color.blue.opacity(0.7) : .clear, lineWidth: 2))
    }

    @ViewBuilder
    private var statusLabel: some View {
        if app.isReadOnlyCheck {
            HStack(spacing: 5) {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                Text("仅检查")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else if app.state == .warning {
            Label("异常", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else if app.state == .rewritten {
            Label("已被写回", systemImage: "arrow.uturn.backward.circle.fill")
                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
        } else {
            HStack(spacing: 5) {
                Circle()
                    .fill(app.state == .on ? Color.green : Color.gray.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text(app.state.rawValue)
                    .font(.caption).foregroundStyle(.secondary)
                if hasBackup {
                    Image(systemName: "externaldrive.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}
