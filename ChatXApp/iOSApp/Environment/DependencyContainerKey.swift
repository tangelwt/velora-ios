import SwiftUI

/// SwiftUI environment key holding the app's `DependencyContainer`.
///
/// Views opt into the container via `@Environment(\.dependencyContainer)`. Tests and
/// previews can swap in a different container via `.environment(\.dependencyContainer, …)`.
private struct DependencyContainerKey: EnvironmentKey {
    static let defaultValue: DependencyContainer = .live
}

extension EnvironmentValues {
    var dependencyContainer: DependencyContainer {
        get { self[DependencyContainerKey.self] }
        set { self[DependencyContainerKey.self] = newValue }
    }
}
