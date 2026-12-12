import SwiftUI

/// 圆形按钮的统一样式。AI 伴侣 / 视频对话 / 生图等页面顶栏都用这一套。
///
/// 黑色透明底（black 0.60）+ 细边框，和输入框、veloraGlass 同一套
/// 深色面（2026-12-13 业主定版）。旧版 Liquid Glass / ultraThinMaterial
/// 在深色 UI 上读作白色毛玻璃，和整体不匹配，已弃用。
struct GlassCircleButton: ViewModifier {

    var size: CGFloat = 40

    func body(content: Content) -> some View {
        content
            .frame(width: size, height: size)
            .background(Circle().fill(Color.black.opacity(0.60)))
            .overlay(
                Circle().stroke(Color.white.opacity(0.11), lineWidth: 1)
            )
            .contentShape(Rectangle())
    }
}

extension View {
    /// 套用统一的圆形深色按钮外观。
    /// 用法：`Image(systemName: "gear").glassCircleButton()`
    func glassCircleButton(size: CGFloat = 40) -> some View {
        self.modifier(GlassCircleButton(size: size))
    }
}
