import SwiftUI

/// Environment key that propagates the active `ThemePref` down the view tree.
/// Every view that needs to react to theme changes reads this instead of
/// calling `UserDefaults` directly, so SwiftUI can track the dependency and
/// re-render when the user switches themes in Settings.
private struct ThemePrefKey: EnvironmentKey {
    static let defaultValue: ThemePref = .pureWhite
}

extension EnvironmentValues {
    var themePref: ThemePref {
        get { self[ThemePrefKey.self] }
        set { self[ThemePrefKey.self] = newValue }
    }
}

/// Convenience modifier: reads `@AppStorage("chatx.theme")` and injects it
/// into the environment. Apply once at the root of the app.
struct ThemeEnvironmentModifier: ViewModifier {
    @AppStorage("chatx.theme") private var pref: ThemePref = .pureWhite

    func body(content: Content) -> some View {
        content
            .environment(\.themePref, pref)
    }
}

extension View {
    func injectTheme() -> some View {
        modifier(ThemeEnvironmentModifier())
    }
}
