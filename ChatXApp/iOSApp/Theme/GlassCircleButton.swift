import SwiftUI

/// 圆形按钮的统一样式。AI 伴侣 / 视频对话 / 生图等页面顶栏都用这一套。
///
struct GlassCircleButton: ViewModifier {

    nonisolated static let diameter: CGFloat = 44
    var size: CGFloat = Self.diameter

    @ViewBuilder
    func body(content: Content) -> some View {
        let label = content
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        if #available(iOS 26.0, *) {
            label.glassEffect(.regular.interactive(), in: Circle())
        } else {
            label.background(.thinMaterial, in: Circle())
        }
    }
}

extension View {
    /// 套用统一的圆形玻璃按钮外观。
    /// 用法：`Image(systemName: "gear").glassCircleButton()`
    func glassCircleButton(size: CGFloat = GlassCircleButton.diameter) -> some View {
        self.modifier(GlassCircleButton(size: size))
    }
}
