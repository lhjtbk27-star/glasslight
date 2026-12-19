import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: GlassStore

    private let columns = [GridItem(.flexible(), spacing: 12),
                           GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    hero
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(store.apps) { app in
                            AppCard(app: app,
                                    busy: store.busyIDs.contains(app.id)) {
                                store.toggle(app)
                            }
                        }
                    }
                    batchButton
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
                Text("直板璃光").font(.system(size: 28, weight: .heavy))
                Text("GLASSLIGHT")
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

    private var batchButton: some View {
        Button {
            store.lightAll()
        } label: {
            Label("一键点亮全部", systemImage: "sparkles")
                .font(.headline)
                .padding(.horizontal, 28).padding(.vertical, 14)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(.cyan).interactive(), in: .capsule)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
    }
}

struct AppCard: View {
    let app: GlassApp
    let busy: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: app.symbol)
                .font(.title3.weight(.bold))
                .frame(width: 40, height: 40)
                .background(app.tint.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
