import SwiftUI
import ChatXCore

/// Empty-state greeting (Requirements 1.3.1–1.3.5).
///
/// Computes the band from the device clock and renders the greeting with exactly
/// one word using the Aurora gradient style (Requirement 1.3.5).
struct GreetingView: View {

    @Environment(\.themePref) private var themePref

    private var greeting: String {
        let now = Date()
        let cal = Calendar.current
        let minute = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let band = Greeting.band(forMinuteOfDay: minute)
        return Greeting.prefix(for: band, languageCode: Locale.current.identifier.starts(with: "zh") ? "zh-Hans" : "en")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text(greeting + "，")
                    .font(ChatXTypography.hero)
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
            }
            HStack(spacing: 0) {
                Text("准备")
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                Text("聊点")
                    .foregroundStyle(AuroraGradient.primary)   // Aurora-accented word per Req 1.3.5
                Text("什么？")
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
            }
            .font(ChatXTypography.hero)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }
}

#Preview {
    GreetingView()
        .frame(maxWidth: .infinity, maxHeight: 200)
        .background(Color.chatxMidnightInk)
}
