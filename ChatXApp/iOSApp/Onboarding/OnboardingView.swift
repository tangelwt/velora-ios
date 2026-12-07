import SwiftUI

/// First-run onboarding (Requirement 1.2). Up to 4 screens describing the four
/// capabilities, ending in Sign in with Apple as the primary CTA + Email Sign Up
/// as a secondary CTA (Requirement 1.2.4 after the auth-strategy refinement).
struct OnboardingView: View {

    let onComplete: () -> Void
    @State private var pageIndex = 0

    private let pages: [OnboardingPage] = [
        .init(title: "Discover", subtitle: "Meet companions with distinct voices, moods, and stories.", systemImage: "sparkles"),
        .init(title: "Chat", subtitle: "Private conversations that remember what matters.", systemImage: "bubble.left.and.bubble.right"),
        .init(title: "Room", subtitle: "Voice, presence, and live moments in one intimate space.", systemImage: "dot.radiowaves.left.and.right"),
        .init(title: "Create", subtitle: "Unlock private photos, clips, and keepsakes as your bond grows.", systemImage: "photo.on.rectangle.angled")
    ]

    var body: some View {
        ZStack {
            ChatXColors.themedBackdropView().ignoresSafeArea()
            VStack(spacing: 0) {
                TabView(selection: $pageIndex) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { idx, page in
                        OnboardingPageView(page: page).tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))

                pageDots.padding(.bottom, 24)

                actionArea
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
            }
        }
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<pages.count, id: \.self) { i in
                Circle()
                    .fill(i == pageIndex ? Color.primary : Color.primary.opacity(0.25))
                    .frame(width: 6, height: 6)
            }
        }
    }

    private var actionArea: some View {
        VStack(spacing: 12) {
            if pageIndex < pages.count - 1 {
                Button("Continue") {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                        pageIndex += 1
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityLabel("Continue to the next page")
            } else {
                // Phase 1 strategy: sign-in is NOT required to use the app. The user
                // gets straight into the experience and only encounters auth at the
                // moment of an upgrade or paid action (paywall / first IAP). This
                // matches the "low-friction onboarding" play we picked over the
                // earlier Sign in with Apple-first design — accounts are anchored
                // to the StoreKit subscription rather than a separate login step.
                Button("Start Velora") {
                    onComplete()
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityLabel("Start Velora")
            }
        }
    }
}

private struct OnboardingPage {
    let title: String
    let subtitle: String
    let systemImage: String
}

private struct OnboardingPageView: View {
    let page: OnboardingPage
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themePref) private var themePref
    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: page.systemImage)
                .font(.system(size: 80, weight: .light))
                .foregroundStyle(AuroraGradient.primary)
                .padding(.bottom, 16)
                .accessibilityHidden(true)
            Text(page.title)
                .font(ChatXTypography.title)
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
            Text(page.subtitle)
                .font(ChatXTypography.body)
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            Spacer()
            Spacer()
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(AuroraGradient.primary)
            )
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.25), lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.6 : 1.0)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

#Preview("Onboarding") {
    OnboardingView(onComplete: {})
}
