import SwiftUI

@main
struct GlasslightApp: App {
    @StateObject private var store = GlassStore()

    var body: some Scene {
        WindowGroup {
            // 系统 TabView 在 iOS 26+ 自动呈现悬浮液态玻璃标签栏，
            // 滚动时自动收缩，不需要自己画。
            TabView {
                Tab("大玻璃", systemImage: "sparkles") {
                    HomeView()
                }
                Tab("探索", systemImage: "safari.fill") {
                    ExploreView()
                }
                Tab("设置", systemImage: "gearshape") {
                    SafetyView()
                }
            }
            .tabBarMinimizeBehavior(.never)
            .environmentObject(store)
        }
    }
}

