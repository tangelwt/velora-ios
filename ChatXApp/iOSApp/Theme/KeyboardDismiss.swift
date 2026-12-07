import SwiftUI
import UIKit

/// 点击空白处收键盘。修复：只在键盘已经弹起时才响应，避免和 TextField 的
/// 第一次点击 focus 冲突（之前会导致需要点 2-3 次才弹键盘）。
extension View {
    func dismissKeyboardOnTap() -> some View {
        self.modifier(DismissKeyboardOnTapModifier())
    }
}

private struct DismissKeyboardOnTapModifier: ViewModifier {
    @State private var keyboardVisible = false

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
            .simultaneousGesture(
                // 只有键盘弹起时这个 gesture 才生效，避免抢占 TextField 第一次点击
                TapGesture().onEnded {
                    guard keyboardVisible else { return }
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil, from: nil, for: nil
                    )
                }
            )
    }
}
