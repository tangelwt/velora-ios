import Foundation
import ChatXCore

public struct CompanionProfileStore: Sendable {
    private let fileURL: URL
    /// Pre-account-isolation file, migrated into the account file on first
    /// load when the caller has claimed legacy ownership for this account.
    private let legacyFileURL: URL?
    /// False for an account-scoped store with no signed-in account: private
    /// profiles must neither be read from nor written to a shared file.
    private let isEnabled: Bool

    public init() {
        self.init(fileURL: CompanionProfileStore.defaultFileURL())
    }

    /// Account-scoped store: each server account gets its own file, so
    /// switching identity on one device cannot surface (or re-sync) the
    /// previous account's created companions. A nil account disables the
    /// store entirely. `migrateLegacy` moves the old shared file into this
    /// account's file on first load; pass it only for the account that owns
    /// the legacy data.
    public init(accountID: String?, migrateLegacy: Bool = false) {
        guard let accountID, !accountID.isEmpty else {
            self.fileURL = CompanionProfileStore.defaultFileURL()
            self.legacyFileURL = nil
            self.isEnabled = false
            return
        }
        self.fileURL = CompanionProfileStore.accountFileURL(accountID: accountID)
        self.legacyFileURL = migrateLegacy ? CompanionProfileStore.defaultFileURL() : nil
        self.isEnabled = true
    }

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.legacyFileURL = nil
        self.isEnabled = true
    }

    public func loadUserCreatedProfiles() throws -> [CompanionProfile] {
        guard isEnabled else { return [] }
        if !FileManager.default.fileExists(atPath: fileURL.path),
           let legacyFileURL,
           FileManager.default.fileExists(atPath: legacyFileURL.path) {
            // Claim the legacy shared file for this account: copy it into
            // the account file first, then remove the shared original so no
            // later account can pick it up.
            let data = try Data(contentsOf: legacyFileURL)
            let profiles = try decoder.decode([CompanionProfile].self, from: data)
            try saveUserCreatedProfiles(profiles)
            try? FileManager.default.removeItem(at: legacyFileURL)
            return profiles.filter(\.isUserCreated)
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return try decoder.decode([CompanionProfile].self, from: data)
    }

    /// Removes this account's profile file (account deletion). Also removes
    /// the legacy shared file when this store was entitled to migrate it, so
    /// deleted companions cannot be resurrected by a later account.
    public func removeAll() {
        guard isEnabled else { return }
        try? FileManager.default.removeItem(at: fileURL)
        if let legacyFileURL {
            try? FileManager.default.removeItem(at: legacyFileURL)
        }
    }

    public func saveUserCreatedProfiles(_ profiles: [CompanionProfile]) throws {
        guard isEnabled else { return }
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

    private static func accountFileURL(accountID: String) -> URL {
        let safe = accountID.map { character -> Character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
                ? character
                : "_"
        }
        return defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("user-companions-\(String(safe)).json")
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
