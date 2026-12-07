import SwiftUI

/// A one-time hint bubble that appears the first time the user taps "+" on the
/// Smart Assistant top bar, telling them how to find their chat history.
///
/// Tappable to dismiss; auto-dismisses after 4 seconds. Persistence handled by
/// the parent via `@AppStorage("chatx.smartAssistant.swipeHintSeen")`.
struct SwipeHintBubble: View {

    let onDismiss: () -> Void
    @Environment(\.themePref) private var themePref

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 12) {
                Image(systemName: "hand.draw.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(ChatXColors.coolAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("找历史对话？")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaptiveColors.primaryText(themePref))
                    Text("从屏幕左边往右滑")
                        .font(.footnote)
                        .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                }
                Spacer(minLength: 8)
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 320)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(AdaptiveColors.cardFill(themePref))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(AdaptiveColors.cardStroke(themePref), lineWidth: 1)
                    )
            )
            .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("找历史对话？从屏幕左边往右滑")
    }
}

#Preview {
    SwipeHintBubble(onDismiss: {})
        .padding()
        .background(ChatXColors.themedBackdropView())
}
