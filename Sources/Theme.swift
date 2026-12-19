import SwiftUI

/// 极光背景：玻璃需要有内容可折射，平背景会让玻璃变成灰胶囊。
struct AuroraBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.12, green: 0.23, blue: 0.54),
                         Color(red: 0.19, green: 0.16, blue: 0.50),
                         Color(red: 0.06, green: 0.09, blue: 0.16)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.cyan.opacity(0.55))
                .frame(width: 340).blur(radius: 90)
                .offset(x: -130, y: -260)
            Circle().fill(Color.purple.opacity(0.50))
                .frame(width: 320).blur(radius: 90)
                .offset(x: 140, y: -120)
            Circle().fill(Color.green.opacity(0.40))
                .frame(width: 360).blur(radius: 100)
                .offset(x: 40, y: 320)
        }
        .ignoresSafeArea()
    }
}

/// 内容卡片：半透明实色 + 内高光，不套玻璃材质（玻璃留给控件层）。
struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.32), lineWidth: 1))
    }
}

extension View {
    func glassCard() -> some View { modifier(CardStyle()) }
}
