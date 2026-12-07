import SwiftUI

public enum ChatXColors {

    // MARK: Cool zone accent — Figma accent cyan #00d8f5
    public static let coolAccent = Color(red: 0.0, green: 0.847, blue: 0.961)

    // MARK: Warm zone — Figma primary #e0368c
    public static let warmAccent = Color(red: 0.878, green: 0.212, blue: 0.549)
    public static let warmBackdrop = LinearGradient(
        colors: [Color(red: 0.027, green: 0.027, blue: 0.059),
                 Color(red: 0.027, green: 0.027, blue: 0.059)],
        startPoint: .top, endPoint: .bottom
    )

    // MARK: Theme backdrop — only warmPurple and pureWhite remain
    @MainActor
    public static func themedBackdrop() -> some ShapeStyle {
        let pref = ThemePref(rawValue: UserDefaults.standard.string(forKey: "chatx.theme") ?? "pureWhite") ?? .pureWhite
        switch pref {
        case .warmPurple: return AnyShapeStyle(warmBackdrop)
        case .pureWhite:  return AnyShapeStyle(Color.white)
        }
    }

    @MainActor
    static func themedBackdropView(pref: ThemePref? = nil) -> some View {
        let resolved = pref ?? (ThemePref(rawValue: UserDefaults.standard.string(forKey: "chatx.theme") ?? "pureWhite") ?? .pureWhite)
        return Group {
            switch resolved {
            case .warmPurple: warmBackdrop
            case .pureWhite:  Color.white
            }
        }
    }

    // MARK: Legacy aliases
    public static let accentViolet = warmAccent
    public static let userBubble   = Color(red: 0.878, green: 0.212, blue: 0.549, opacity: 0.12)
    public static let hairline     = Color.white.opacity(0.08)
    public static let glass        = Color.white.opacity(0.08)

    // canvas kept for any remaining references — now maps to white
    public static let canvas = Color.white
}

extension Color {
    static let chatxWarmWhite   = Color(red: 0.980, green: 0.980, blue: 0.969)
    static let chatxMidnightInk = Color.white   // removed dark — maps to white
}
