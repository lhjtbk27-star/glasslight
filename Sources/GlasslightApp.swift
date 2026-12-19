import SwiftUI

@main
struct GlasslightApp: App {
    @StateObject private var store = GlassStore()

    var body: some Scene {
        WindowGroup {
            // 系统 TabView 在 iOS 26+ 自动呈现悬浮液态玻璃标签栏，
            // 滚动时自动收缩，不需要自己画。
            TabView {
                Tab("璃光", systemImage: "sparkles") {
                    HomeView()
                }
                Tab("探索", systemImage: "safari.fill") {
                    ExploreView()
                }
                Tab("安全", systemImage: "shield.fill") {
                    SafetyView()
                }
                Tab("关于", systemImage: "info.circle.fill") {
                    AboutView()
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .environmentObject(store)
        }
    }
}

struct AboutView: View {
    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 44, weight: .bold))
                    .frame(width: 92, height: 92)
                    .glassEffect(.regular.tint(.cyan), in: .rect(cornerRadius: 26))
                Text("直板璃光").font(.title.bold())
                Text("Glasslight · 给直板 iPhone 的液态玻璃开关")
                    .font(.subheadline).opacity(0.85)
                Text("核心模块基于开源项目 GlassForSlabs、LiquidGlassHelper 与 hotd0g（GPL-3.0），界面与品牌为本项目原创。免费开源，禁止倒卖与付费代装。")
                    .font(.footnote).opacity(0.75)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Spacer()
            }
            .padding(.top, 60)
        }
        .foregroundStyle(.white)
    }
}
