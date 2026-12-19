import SwiftUI

/// 浅色底（参考 Loon 的清爽仪表盘风）：近白带一点蓝灰，
/// 让白色卡片和底部玻璃标签栏都立得住。
struct AuroraBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(
            colors: scheme == .dark
                ? [Color(red: 0.05, green: 0.06, blue: 0.10),
                   Color(red: 0.04, green: 0.05, blue: 0.08),
                   Color(red: 0.03, green: 0.04, blue: 0.07)]
                : [Color(red: 0.96, green: 0.97, blue: 0.99),
                   Color(red: 0.93, green: 0.95, blue: 0.98),
                   Color(red: 0.90, green: 0.93, blue: 0.97)],
            startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    }
}

/// 内容卡片：纯白、大圆角、轻阴影（Loon 式模块卡）。
struct CardStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.05), radius: 12, y: 4)
    }
}

extension View {
    func glassCard() -> some View { modifier(CardStyle()) }
}

/// App 原版图标（构建时从 App Store 官方源抓取的干净版），缺失时回退到符号。
struct AppIconView: View {
    let app: GlassApp
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let ui = UIImage(named: app.id) {
                Image(uiImage: ui)
                    .resizable()
                    .scaledToFill()
                    // TikTok 等图标自带白边，放大裁掉
                    .scaleEffect(app.id == "tiktok" ? 1.12 : 1.0)
            } else {
                Image(systemName: app.symbol)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(app.tint.gradient,
                                in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
    }
}
