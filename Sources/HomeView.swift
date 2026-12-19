import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: GlassStore
    @State private var selected: Set<String> = []

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    hero
                    batchBar
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(store.apps) { app in
                            AppCard(app: app,
                                    busy: store.busyIDs.contains(app.id),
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
            }
        }
        .foregroundStyle(.white)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("大玻璃").font(.system(size: 28, weight: .heavy))
                Text("BIGGLASS")
                    .font(.caption2.weight(.semibold)).kerning(3).opacity(0.75)
            }
            Spacer()
            Label(store.channelHealthy ? "通道正常" : "通道异常",
                  systemImage: store.channelHealthy ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(store.litCount) / \(store.apps.count) 已点亮")
                .font(.system(size: 40, weight: .heavy))
                .contentTransition(.numericText())
                .animation(.spring, value: store.litCount)
            Text("给直板 iPhone 的液态玻璃开关")
                .font(.subheadline).opacity(0.85)
        }
    }

    /// 批量操作收进顶部一条玻璃栏：全选 / 点亮 / 关闭，
    /// 不再悬浮在底部和标签栏打架。
    private var batchBar: some View {
        HStack(spacing: 0) {
            batchItem(selected.isEmpty ? "全选" : "已选 \(selected.count)",
                      icon: selected.isEmpty ? "checkmark.circle" : "checkmark.circle.fill") {
                selected = selected.count == store.apps.count
                    ? [] : Set(store.apps.map(\.id))
            }
            Divider().frame(height: 22).overlay(Color.white.opacity(0.35))
            batchItem("一键点亮", icon: "sparkles") {
                store.setAll(true, ids: selected)
            }
            Divider().frame(height: 22).overlay(Color.white.opacity(0.35))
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
    let selected: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                AppIconView(app: app, size: 44)
                Spacer()
                Button(action: onSelect) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Color.cyan : Color.white.opacity(0.45))
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 10)
            Text(app.name).font(.headline)
            Text(app.subtitle).font(.caption).opacity(0.8)
                .padding(.bottom, 14)
            HStack {
                HStack(spacing: 5) {
                    Circle()
                        .fill(app.state == .on ? Color.green : Color.white.opacity(0.4))
                        .frame(width: 7, height: 7)
                    Text(app.state.rawValue).font(.caption)
                }
                Spacer()
                if busy {
                    ProgressView().tint(.white)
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
    }
}
