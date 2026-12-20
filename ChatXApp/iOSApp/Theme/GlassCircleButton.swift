import SwiftUI

/// 圆形按钮的统一样式。AI 伴侣 / 视频对话 / 生图等页面顶栏都用这一套。
///
struct GlassCircleButton: ViewModifier {

    var size: CGFloat = 40

    @ViewBuilder
    func body(content: Content) -> some View {
        let label = content
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        if #available(iOS 26.0, *) {
            label.glassEffect(.regular.tint(.black.opacity(0.25)).interactive(), in: Circle())
        } else {
            label.background(Circle().fill(Color.black.opacity(0.60)))
                .overlay(Circle().stroke(Color.white.opacity(0.11), lineWidth: 1))
        }
    }
}

extension View {
    /// 套用统一的圆形深色按钮外观。
    /// 用法：`Image(systemName: "gear").glassCircleButton()`
    func glassCircleButton(size: CGFloat = 40) -> some View {
        self.modifier(GlassCircleButton(size: size))
    }
}
