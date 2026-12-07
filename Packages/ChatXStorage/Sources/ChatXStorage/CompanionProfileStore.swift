import Foundation
import ChatXCore

public struct CompanionProfileStore: Sendable {
    private let fileURL: URL

    public init() {
        self.init(fileURL: CompanionProfileStore.defaultFileURL())
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func loadUserCreatedProfiles() throws -> [CompanionProfile] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return try decoder.decode([CompanionProfile].self, from: data)
    }

    public func saveUserCreatedProfiles(_ profiles: [CompanionProfile]) throws {
        let userCreated = profiles.filter(\.isUserCreated)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(userCreated)
        do {
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // A directory that exists but can't be written into fails atomic
            // writes while reads keep working — every new companion silently
            // lost (2026-07-19 incident: the dir had been created by an
            // external restore tool). Heal the directory and retry once.
            try Self.healDirectory(directory)
            try data.write(to: fileURL, options: [.atomic])
        }
    }

    /// Makes `directory` writable again. chmod first; if that isn't enough,
    /// rename the broken directory aside (a parent-directory operation that
    /// works even when the directory itself can't be written into), recreate
    /// it fresh, and migrate the old contents back (reads still work on the
    /// broken one). Recurses upward first in case the whole chain was created
    /// with broken attributes — Library is always healthy, so recursion stops.
    static func healDirectory(_ directory: URL) throws {
        let fm = FileManager.default

        let parent = directory.deletingLastPathComponent()
        if fm.fileExists(atPath: parent.path), !fm.isWritableFile(atPath: parent.path) {
            try healDirectory(parent)
        }
        guard fm.fileExists(atPath: directory.path) else {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            return
        }

        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        if fm.isWritableFile(atPath: directory.path) { return }

        let aside = parent.appendingPathComponent(
            "\(directory.lastPathComponent)-broken-\(UUID().uuidString.prefix(6))",
            isDirectory: true
        )
        try fm.moveItem(at: directory, to: aside)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if let items = try? fm.contentsOfDirectory(at: aside, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.copyItem(at: item, to: directory.appendingPathComponent(item.lastPathComponent))
            }
        }
        try? fm.removeItem(at: aside)
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Velora", isDirectory: true)
            .appendingPathComponent("user-companions.json")
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private var decoder: JSONDecoder {
        JSONDecoder()
    }
}
