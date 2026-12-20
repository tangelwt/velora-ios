import SwiftUI
import ChatXCore

/// Declared-age gate (batch 3). Velora is an adults-only app: nobody
/// reaches the main interface before affirming they are 18 or older.
/// The affirmation is persisted with a version so a future policy change
/// can re-prompt; killing and relaunching the app does not bypass it —
/// unconfirmed installs (including existing users updating to this
/// build) stay on the gate.
enum AgeGate {
    static let confirmedVersionKey = "velora.ageGate.confirmedVersion"
    static let currentVersion = 1

    static var isConfirmed: Bool {
        UserDefaults.standard.integer(forKey: confirmedVersionKey) >= currentVersion
    }
}

/// One-time third-party AI consent (batch 3 adjustment). Chat text,
/// photos, and voice recordings are sent to third-party AI providers
/// to generate replies, images, and speech; that is disclosed and
/// consented to once, right after the age gate and before the main
/// interface (and before any session/sync work runs). Declining keeps
/// the app on a blocked page — companions cannot reply without it.
/// Persisted with a version so a future disclosure change re-prompts.
enum ThirdPartyAIConsent {
    static let confirmedVersionKey = "velora.thirdPartyAIConsent.confirmedVersion"
    static let currentVersion = 1

    static var isConfirmed: Bool {
        UserDefaults.standard.integer(forKey: confirmedVersionKey) >= currentVersion
    }
}

struct RootView: View {

    @AppStorage(AgeGate.confirmedVersionKey) private var ageGateConfirmedVersion: Int = 0
    @AppStorage(ThirdPartyAIConsent.confirmedVersionKey) private var aiConsentVersion: Int = 0
    @AppStorage("chatx.theme") private var themePref: ThemePref = .pureWhite

    var body: some View {
        if ageGateConfirmedVersion < AgeGate.currentVersion {
            AgeGateView {
                ageGateConfirmedVersion = AgeGate.currentVersion
            }
        } else if aiConsentVersion < ThirdPartyAIConsent.currentVersion {
            ThirdPartyAIConsentView {
                aiConsentVersion = ThirdPartyAIConsent.currentVersion
            }
        } else {
            GlobalCompanionPrototypeRootView()
                .background(ChatXColors.themedBackdropView().ignoresSafeArea())
        }
    }
}

/// Full-screen 18+ affirmation in the app's dark velvet design language.
/// Choosing "under 18" leads to a blocked page with no path into the app
/// (only back to this gate, where affirming 18+ is still required).
private struct AgeGateView: View {
    let onConfirmAdult: () -> Void

    @State private var declaredUnderAge = false

    // Same palette as the redesign (VeloraRedesign is private to the
    // companion feature file, so the values are restated here).
    private static let background = Color(red: 0x07 / 255, green: 0x05 / 255, blue: 0x0F / 255)
    private static let background2 = Color(red: 0x1B / 255, green: 0x14 / 255, blue: 0x36 / 255)
    private static let ink = Color(red: 0xF8 / 255, green: 0xEE / 255, blue: 0xF4 / 255)
    private static let sub = Color(red: 0xC3 / 255, green: 0xA9 / 255, blue: 0xC4 / 255)
    private static let faint = Color(red: 0x97 / 255, green: 0x7E / 255, blue: 0x9E / 255)
    private static let ctaTint = Color(red: 0xF2 / 255, green: 0x8B / 255, blue: 0xB4 / 255)
    private static let ctaGradient = LinearGradient(
        colors: [
            Color(red: 0xFF / 255, green: 0xC2 / 255, blue: 0xD6 / 255),
            ctaTint,
            Color(red: 0xDD / 255, green: 0x6D / 255, blue: 0x9E / 255)
        ],
        startPoint: .top, endPoint: .bottom
    )

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Self.background2, Self.background],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                Text("VELORA")
                    .font(.system(size: 15, weight: .heavy))
                    .tracking(6)
                    .foregroundStyle(Self.faint)

                if declaredUnderAge {
                    blockedContent
                } else {
                    gateContent
                }

                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 32)
        }
        .preferredColorScheme(.dark)
    }

    private var gateContent: some View {
        VStack(spacing: 0) {
            Text(String(localized: "Adults only"))
                .font(.system(size: 38, weight: .semibold, design: .serif))
                .foregroundStyle(Self.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 22)

            Text(String(localized: "Velora is made for adults. You must be 18 or older to use this app."))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Self.sub)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 14)

            Button {
                onConfirmAdult()
            } label: {
                Text(String(localized: "I am 18 or older"))
                    .font(.system(size: 16.5, weight: .heavy))
                    .foregroundStyle(Color(red: 0x2A / 255, green: 0x0E / 255, blue: 0x1C / 255))
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .legacyButtonDecoration { label in
                        label.background(Self.ctaGradient, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    }
            }
            .nativeProminentGlassButton(tint: Self.ctaTint, legacy: PlainButtonStyle())
            .padding(.top, 36)

            Button {
                declaredUnderAge = true
            } label: {
                Text(String(localized: "I am under 18"))
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(Self.sub)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .legacyButtonDecoration { label in
                        label.background(Color.white.opacity(0.06), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    }
            }
            .nativeGlassButton(legacy: PlainButtonStyle())
            .padding(.top, 12)
        }
    }

    private var blockedContent: some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Self.sub)
                .padding(.top, 30)

            Text(String(localized: "Velora is for adults only"))
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(Self.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 18)

            Text(String(localized: "This app is only for people aged 18 and over, so it can't be used on this device yet. Please come back when you're 18."))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Self.sub)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 14)

            Button {
                declaredUnderAge = false
            } label: {
                Text(String(localized: "Back"))
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(Self.faint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
            }
            .buttonStyle(.plain)
            .padding(.top, 28)
        }
    }
}

/// Full-screen third-party AI disclosure + consent, same design
/// language as the age gate. Declining leads to a blocked page
/// explaining AI features stay off, with a path back to consent.
private struct ThirdPartyAIConsentView: View {
    let onConsent: () -> Void

    @State private var declined = false

    private static let background = Color(red: 0x07 / 255, green: 0x05 / 255, blue: 0x0F / 255)
    private static let background2 = Color(red: 0x1B / 255, green: 0x14 / 255, blue: 0x36 / 255)
    private static let ink = Color(red: 0xF8 / 255, green: 0xEE / 255, blue: 0xF4 / 255)
    private static let sub = Color(red: 0xC3 / 255, green: 0xA9 / 255, blue: 0xC4 / 255)
    private static let faint = Color(red: 0x97 / 255, green: 0x7E / 255, blue: 0x9E / 255)
    private static let ctaTint = Color(red: 0xF2 / 255, green: 0x8B / 255, blue: 0xB4 / 255)
    private static let ctaGradient = LinearGradient(
        colors: [
            Color(red: 0xFF / 255, green: 0xC2 / 255, blue: 0xD6 / 255),
            ctaTint,
            Color(red: 0xDD / 255, green: 0x6D / 255, blue: 0x9E / 255)
        ],
        startPoint: .top, endPoint: .bottom
    )

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Self.background2, Self.background],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                Text("VELORA")
                    .font(.system(size: 15, weight: .heavy))
                    .tracking(6)
                    .foregroundStyle(Self.faint)

                if declined {
                    declinedContent
                } else {
                    consentContent
                }

                Spacer()
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 32)
        }
        .preferredColorScheme(.dark)
    }

    private var consentContent: some View {
        VStack(spacing: 0) {
            Text(String(localized: "Your content and AI services"))
                .font(.system(size: 32, weight: .semibold, design: .serif))
                .foregroundStyle(Self.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 22)

            Text(String(localized: "Velora's companions are powered by third-party AI services. When you send a chat message, photo, or voice recording, that content is sent to those providers so they can generate replies, images, and speech for you. Please don't share anything you wouldn't want processed by an AI service."))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Self.sub)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 14)

            Link(String(localized: "Read our Privacy Policy"), destination: URL(string: "https://www.velora.black/privacy.html")!)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Self.ink)
                .padding(.top, 18)

            Button {
                onConsent()
            } label: {
                Text(String(localized: "I agree"))
                    .font(.system(size: 16.5, weight: .heavy))
                    .foregroundStyle(Color(red: 0x2A / 255, green: 0x0E / 255, blue: 0x1C / 255))
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .legacyButtonDecoration { label in
                        label.background(Self.ctaGradient, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                    }
            }
            .nativeProminentGlassButton(tint: Self.ctaTint, legacy: PlainButtonStyle())
            .padding(.top, 36)

            Button {
                declined = true
            } label: {
                Text(String(localized: "Not now"))
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(Self.sub)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .legacyButtonDecoration { label in
                        label.background(Color.white.opacity(0.06), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    }
            }
            .nativeGlassButton(legacy: PlainButtonStyle())
            .padding(.top, 12)
        }
    }

    private var declinedContent: some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Self.sub)
                .padding(.top, 30)

            Text(String(localized: "AI features are off"))
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(Self.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 18)

            Text(String(localized: "Without this consent, Velora can't send your messages, photos, or voice to AI services, so companions can't reply. You can change your mind anytime."))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Self.sub)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 14)

            Button {
                declined = false
            } label: {
                Text(String(localized: "Back"))
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(Self.faint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
            }
            .buttonStyle(.plain)
            .padding(.top, 28)
        }
    }
}

#Preview("Root — age gate") {
    RootView()
        .onAppear {
            UserDefaults.standard.removeObject(forKey: AgeGate.confirmedVersionKey)
        }
}
