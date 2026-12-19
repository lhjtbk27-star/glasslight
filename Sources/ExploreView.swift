import SwiftUI

/// 探索页：还没覆盖、值得验证的候选 App。
/// 验证标准：包里已有玻璃界面、开关在本地配置、可备份还原。
struct ExploreView: View {
    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("探索").font(.system(size: 28, weight: .heavy))
                    Text("这些 App 已适配折叠屏，包里大概率埋了玻璃界面，正在逐个验证能不能在直板机上点亮。")
                        .font(.subheadline).opacity(0.85)
                    ForEach(GlassApp.candidates) { app in
                        HStack(spacing: 12) {
                            Image(systemName: app.symbol)
                                .frame(width: 38, height: 38)
                                .background(app.tint.gradient,
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.headline)
                                Text(app.subtitle).font(.caption).opacity(0.8)
                            }
                            Spacer()
                            Text("待验证")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .glassEffect(.regular, in: .capsule)
                        }
                        .padding(14)
                        .glassCard()
                    }
                }
                .padding(20)
                .padding(.bottom, 24)
            }
        }
        .foregroundStyle(.white)
    }
}
