import SwiftUI

/// First-time hint shown the first time the user lands on 生图 or 视频 — points
/// out that swiping left or right between pages is how they navigate when the
/// tab bar is hidden.
///
/// Tappable to dismiss, auto-dismisses after 3.5 s. Persistence is owned by
/// the parent through `@AppStorage("chatx.swipeNavHintSeen")` so the bubble
/// shows at most once across the app's lifetime.
struct SwipeNavigationHint: View {

    let onDismiss: () -> Void
    @Environment(\.themePref) private var themePref

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 12) {
                Image(systemName: "hand.draw.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(AuroraGradient.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("左右滑动切换页面")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AdaptiveColors.primaryText(themePref))
                    Text("生图 / 视频 / AI 伴侣 一滑就到")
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
        .accessibilityLabel("左右滑动切换页面")
    }
}

#Preview {
    SwipeNavigationHint(onDismiss: {})
        .padding()
        .background(ChatXColors.themedBackdropView())
}
