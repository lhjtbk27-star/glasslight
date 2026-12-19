import SwiftUI

/// 探索页：还没覆盖、值得验证的候选 App。
/// 验证标准：包里已有玻璃界面、开关在本地配置、可备份还原。
struct ExploreView: View {
    var body: some View {
        NavigationStack {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("这些 App 已适配折叠屏，包里大概率埋了玻璃界面，正在逐个验证能不能在直板机上点亮。")
                        .font(.subheadline).opacity(0.85)
                    ForEach(GlassApp.candidates) { app in
                        HStack(spacing: 12) {
                            AppIconView(app: app, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.headline)
                                Text(app.subtitle.replacingOccurrences(of: " · 待验证", with: "")).font(.caption).opacity(0.8)
                            }
                            Spacer()
                            HStack(spacing: 5) {
                                Circle().fill(Color.orange).frame(width: 7, height: 7)
                                Text("待验证")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(14)
                        .glassCard()
                    }
                }
                .padding(20)
                .padding(.bottom, 24)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .navigationTitle("探索")
        .navigationBarTitleDisplayMode(.large)
        }

    }
}

// 探索页状态点样式
