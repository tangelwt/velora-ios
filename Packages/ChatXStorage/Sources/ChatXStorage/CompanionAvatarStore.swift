import Foundation
import ChatXCore

public struct CompanionAvatarStore: Sendable {
    private let directoryURL: URL

    public init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.init(directoryURL: base
            .appendingPathComponent("Velora", isDirectory: true)
            .appendingPathComponent("avatars", isDirectory: true))
    }

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
    }

    public func saveAvatarData(_ data: Data, id: String) throws -> CompanionAvatarSource {
        let fileName = "\(id).jpg"
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: fileName), options: [.atomic])
        } catch {
            // Same unwritable-directory heal as CompanionProfileStore — the
            // parent "Velora" dir may block subdirectory creation too.
            try? CompanionProfileStore.healDirectory(directoryURL.deletingLastPathComponent())
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directoryURL.path)
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: fileName), options: [.atomic])
        }
        return .localImage(fileName: fileName)
    }

    public func fileURL(for fileName: String) -> URL {
        directoryURL.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Removes a previously saved local avatar file. Safe to call with a
    /// source that isn't `.localImage` (no-op) or a file that's already gone.
    public func deleteAvatar(_ source: CompanionAvatarSource) {
        guard case .localImage(let fileName) = source else { return }
        try? FileManager.default.removeItem(at: fileURL(for: fileName))
    }
}
