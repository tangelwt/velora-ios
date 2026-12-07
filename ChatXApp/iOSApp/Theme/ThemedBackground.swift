import SwiftUI

/// Applies the current theme's backdrop as the view's background.
/// Reads `@Environment(\.themePref)` so SwiftUI re-renders when the user
/// switches themes in Settings — fixing the "stale background" bug.
struct ThemedBackground: ViewModifier {
    @Environment(\.themePref) private var pref

    func body(content: Content) -> some View {
        content
            .background(
                ChatXColors.themedBackdropView(pref: pref)
                    .ignoresSafeArea()
            )
    }
}

extension View {
    /// Applies the themed backdrop as the view's background, reactive to
    /// theme changes.
    func themedBackground() -> some View {
        modifier(ThemedBackground())
    }
}
