import SwiftUI

/// Semantic color tokens that adapt between dark themes and the pure-white
/// light theme.
///
/// **Only checks `ThemePref`** — not `ColorScheme`. This avoids the one-frame
/// lag where `preferredColorScheme` hasn't propagated yet but the pref has
/// already changed, causing "white cards on dark background" or vice versa.
enum AdaptiveColors {

    private static func isLight(_ pref: ThemePref) -> Bool {
        pref == .pureWhite
    }

    // MARK: Text

    static func primaryText(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.10, green: 0.10, blue: 0.10) : .white
    }

    static func secondaryText(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.40, green: 0.40, blue: 0.40) : Color.white.opacity(0.65)
    }

    static func tertiaryText(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.50, green: 0.50, blue: 0.53) : Color.white.opacity(0.40)
    }

    // MARK: Surfaces

    static func cardFill(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.94, green: 0.94, blue: 0.96) : Color.white.opacity(0.06)
    }

    static func cardStroke(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.82, green: 0.82, blue: 0.86) : Color.white.opacity(0.08)
    }

    static func inputFill(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.91, green: 0.91, blue: 0.93) : Color.white.opacity(0.08)
    }

    static func divider(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.82, green: 0.82, blue: 0.86) : Color.white.opacity(0.06)
    }

    // MARK: Bubbles

    static func userBubble(_ pref: ThemePref) -> Color {
        isLight(pref)
            ? Color(red: 0.88, green: 0.84, blue: 1.00)
            : Color(red: 0.486, green: 0.361, blue: 1.000, opacity: 0.12)
    }

    static func userBubbleText(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.15, green: 0.05, blue: 0.40) : .white
    }

    // MARK: Tinted surfaces

    static func subtleCardFill(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.90, green: 0.90, blue: 0.93) : Color.white.opacity(0.04)
    }

    static func subtleCardStroke(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.76, green: 0.76, blue: 0.80) : Color.white.opacity(0.06)
    }

    static func chipFill(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.84, green: 0.84, blue: 0.88) : Color.white.opacity(0.12)
    }

    static func composerFill(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.88, green: 0.88, blue: 0.91) : Color.white.opacity(0.08)
    }

    static func composerStroke(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.76, green: 0.76, blue: 0.80) : Color.white.opacity(0.05)
    }

    static func iconSecondary(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.30, green: 0.30, blue: 0.35) : Color.white.opacity(0.6)
    }

    static func hairline(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(red: 0.80, green: 0.80, blue: 0.84) : Color.white.opacity(0.04)
    }

    // MARK: Toast

    /// 浮动提示胶囊背景。深色主题用半透明黑，浅色主题用不透明深灰，确保白色文字在两种主题下都清晰可见。
    static func toastBackground(_ pref: ThemePref) -> Color {
        isLight(pref) ? Color(white: 0.18) : Color.black.opacity(0.78)
    }
}
