import SwiftUI

/// Suggestion chip from Requirement 1.4.
struct SuggestionChip: View {

    let text: String
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(ChatXTypography.chipText)
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(AdaptiveColors.cardFill(themePref))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(AdaptiveColors.cardStroke(themePref), lineWidth: 1)
                        )
                )
        }
        .accessibilityLabel(text)
    }
}

#Preview {
    VStack(spacing: 12) {
        SuggestionChip(text: "帮我写一封邮件") {}
        SuggestionChip(text: "翻译这段中文") {}
    }
    .padding()
    .background(Color.chatxMidnightInk)
}
