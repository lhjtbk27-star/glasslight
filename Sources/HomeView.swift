import SwiftUI

/// 首页：融合 Loon 仪表盘布局——大品牌字 + 总开关、
/// 双渐变数据卡、分区标题 + 批量胶囊、白色模块卡网格。
struct HomeView: View {
    @EnvironmentObject private var store: GlassStore
    @State private var selected: Set<String> = []
    @State private var editing = false

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    private var operable: [GlassApp] { store.apps.filter { $0.state != .readOnly } }
    private var allOn: Bool { !operable.isEmpty && operable.allSatisfy { $0.state == .on } }

    var body: some View {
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
                            AppCard(app: app,
                                    busy: store.busyIDs.contains(app.id),
                                    editing: editing,
                                    selected: selected.contains(app.id),
                                    onSelect: {
                                        if selected.contains(app.id) { selected.remove(app.id) }
                                        else { selected.insert(app.id) }
                                    }) {
                                store.toggle(app)
                            }
                        }
                    }
                }
                .padding(20)
                .padding(.bottom, 24)
                .animation(.spring(duration: 0.35), value: editing)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center) {
                Text("BIGGLASS")
                    .font(.system(size: 36, weight: .heavy))
                    .foregroundStyle(
                        LinearGradient(colors: [.cyan, .blue, .purple],
                                       startPoint: .leading, endPoint: .trailing))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { allOn },
                    set: { store.setAll($0, ids: []) }))
                    .labelsHidden()
                    .tint(.orange)
                    .scaleEffect(1.25, anchor: .trailing)
            }
            Label(store.channelHealthy ? "大玻璃 · 通道正常" : "大玻璃 · 通道异常",
                  systemImage: store.channelHealthy ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.cyan)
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
                    .animation(.spring, value: value)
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

    private var sectionHeader: some View {
        HStack {
            Text("应用").font(.system(size: 26, weight: .bold))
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
    }

    /// 批量栏只在编辑模式出现，收在分区标题下，不悬浮。
    private var batchBar: some View {
        HStack(spacing: 0) {
            batchItem(selected.isEmpty ? "全选" : "已选 \(selected.count)",
                      icon: selected.isEmpty ? "checkmark.circle" : "checkmark.circle.fill") {
                selected = selected.count == operable.count
                    ? [] : Set(operable.map(\.id))
            }
            Divider().frame(height: 22)
            batchItem("一键点亮", icon: "sparkles") {
                store.setAll(true, ids: selected)
            }
            Divider().frame(height: 22)
            batchItem("一键关闭", icon: "moon.fill") {
                store.setAll(false, ids: selected)
            }
        }
        .padding(.vertical, 6)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func batchItem(_ title: String, icon: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AppCard: View {
    let app: GlassApp
    let busy: Bool
    let editing: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                AppIconView(app: app, size: 46)
                Spacer()
                if editing {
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
                HStack(spacing: 5) {
                    Circle()
                        .fill(app.state == .on ? Color.green : Color.gray.opacity(0.35))
                        .frame(width: 7, height: 7)
                    Text(app.state.rawValue)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if busy {
                    ProgressView()
                } else {
                    Toggle("", isOn: Binding(
                        get: { app.state == .on },
                        set: { _ in onToggle() }))
                        .labelsHidden()
                        .disabled(app.state == .readOnly)
                }
            }
        }
        .padding(14)
        .glassCard()
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(editing && selected ? Color.blue.opacity(0.7) : .clear, lineWidth: 2))
    }
}
