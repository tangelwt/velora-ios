import Foundation
import SwiftData
import ChatXStorage

/// App-wide SwiftData stack. Mounts a `ModelContainer` over the schema declared
/// in `ChatXSchema.allModels`. Stored on disk so chat history, draw gallery,
/// and memory items persist across app relaunches.
///
/// Phase 1 keeps the container local-only. Phase 3 will add CloudKit sync for
/// premium users via the same models (Requirement 7.6).
@MainActor
final class PersistenceController {

    static let shared = PersistenceController()

    let container: ModelContainer

    /// Foreground SwiftData context. UI code reads/writes through this.
    var mainContext: ModelContext { container.mainContext }

    private init() {
        let schema = Schema(ChatXSchema.allModels)
        let config = ModelConfiguration(
            "VeloraStore",
            schema: schema,
            isStoredInMemoryOnly: false,
            allowsSave: true,
            cloudKitDatabase: .none
        )
        do {
            self.container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            #if DEBUG
            print("⚠️ SwiftData persistent store failed (\(error)); falling back to in-memory store.")
            #endif
            let fallback = ModelConfiguration(
                "VeloraStore-Memory",
                schema: schema,
                isStoredInMemoryOnly: true
            )
            // swiftlint:disable:next force_try
            self.container = try! ModelContainer(for: schema, configurations: [fallback])
        }
    }

    /// SwiftUI preview-friendly factory. Returns an isolated in-memory container
    /// so previews don't read or write production data.
    static func previewContainer() -> ModelContainer {
        let schema = Schema(ChatXSchema.allModels)
        let cfg = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        // swiftlint:disable:next force_try
        return try! ModelContainer(for: schema, configurations: [cfg])
    }
}
