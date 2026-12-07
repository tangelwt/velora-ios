import SwiftUI

/// 圆形液态玻璃按钮的统一样式。AI 伴侣 / 视频对话 / 生图等页面顶栏都用这一套。
///
/// iOS 26 走真正的 Liquid Glass（`.glassEffect(.regular.tint(.clear))`）；
/// iOS 17/18 fallback 到 ultraThinMaterial。两种实现外观接近，确保兼容。
///
/// 显式设置 `tint(.clear)` 是为了防止页面级的 `.tint(...)`（例如 AI 伴侣 tab 的
/// warmAccent 紫色）渗透到玻璃材质里把按钮整体染色。
struct GlassCircleButton: ViewModifier {

    var size: CGFloat = 40

    func body(content: Content) -> some View {
        content
            .frame(width: size, height: size)
            .background {
                if #available(iOS 26.0, *) {
                    Circle().glassEffect(.regular.tint(.clear), in: Circle())
                } else {
                    Circle().fill(.ultraThinMaterial)
                }
            }
            .overlay(
                Circle().stroke(Color.gray.opacity(0.25), lineWidth: 0.5)
            )
            .contentShape(Rectangle())
    }
}

extension View {
    /// 套用统一的圆形液态玻璃按钮外观。
    /// 用法：`Image(systemName: "gear").glassCircleButton()`
    func glassCircleButton(size: CGFloat = 40) -> some View {
        self.modifier(GlassCircleButton(size: size))
    }
}
