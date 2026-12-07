import SwiftUI

/// The signature visual symbol of Velora — a soft aurora running violet → cyan → soft pink.
///
/// Used sparingly per design §1: the home greeting accent, AI thinking states, the
/// memory page, and premium upgrade pages. Avoid splashing it across every screen
/// or it loses its meaning.
public enum AuroraGradient {

    /// Default aurora used for accents and primary brand moments.
    public static let primary = LinearGradient(
        colors: [
            Color(red: 0.486, green: 0.361, blue: 1.000),  // #7C5CFF violet
            Color(red: 0.404, green: 0.851, blue: 0.937),  // soft cyan
            Color(red: 0.984, green: 0.706, blue: 0.851)   // soft pink
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Violet-leaning aurora used for the "正在思考" loading state (Requirement 3.14.1).
    public static let thinking = LinearGradient(
        colors: [
            Color(red: 0.486, green: 0.361, blue: 1.000),
            Color(red: 0.620, green: 0.439, blue: 0.973)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Cyan-leaning aurora for "正在阅读资料" (Requirement 3.14.2).
    public static let reading = LinearGradient(
        colors: [
            Color(red: 0.298, green: 0.831, blue: 0.937),
            Color(red: 0.486, green: 0.694, blue: 0.918)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Pink-leaning aurora for "正在形成答案" (Requirement 3.14.3).
    public static let forming = LinearGradient(
        colors: [
            Color(red: 0.984, green: 0.706, blue: 0.851),
            Color(red: 0.949, green: 0.553, blue: 0.737)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// Companion-tab warm palette per design §2.5.3 (Requirement 5.1.3).
    public static let companion = LinearGradient(
        colors: [
            Color(red: 0.169, green: 0.106, blue: 0.227),  // deep plum
            Color(red: 0.239, green: 0.145, blue: 0.251),  // muted rose
            Color(red: 0.913, green: 0.706, blue: 0.722)   // rose-gold accent
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Apply the aurora gradient to text. Use sparingly — exactly one word of the
/// greeting per Requirement 1.3.5.
public extension View {
    func auroraText() -> some View {
        self.foregroundStyle(AuroraGradient.primary)
    }
}
