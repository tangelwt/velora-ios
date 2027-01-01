#if canImport(CryptoKit)
import Foundation
import CryptoKit

/// An unresolved network operation survives reconnects and process restarts.
/// Store only hashes and random IDs, never prompts, reference photos or tokens.
public struct MediaRetryToken: Sendable {
    public enum Feature: String, Sendable { case image, voice }
    private static let lock = NSLock()
    private let namespace: String
    private let fingerprint: String
    public let id: String

    private static func digest(_ bytes: Data) -> String {
        Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    private static func key(_ account: String, _ feature: Feature) -> String {
        "velora.pendingMedia." + feature.rawValue + "." + digest(Data(account.utf8))
    }

    public init(account: String, feature: Feature, endpoint: URL, input: Data) {
        let key = Self.key(account, feature)
        let hash = Self.digest(Data(endpoint.absoluteString.utf8) + Data([0]) + input)
        namespace = key
        fingerprint = hash
        id = Self.lock.withLock {
            var entries = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            if let existing = entries[hash] { return existing }
            let newID = UUID().uuidString
            entries[hash] = newID
            UserDefaults.standard.set(entries, forKey: key)
            return newID
        }
    }

    public static func purge(account: String) {
        lock.withLock {
            for feature in [Feature.image, .voice] {
                UserDefaults.standard.removeObject(forKey: key(account, feature))
            }
        }
    }

    public static func hasPending(account: String, feature: Feature) -> Bool {
        lock.withLock {
            UserDefaults.standard.dictionary(forKey: key(account, feature))?.isEmpty == false
        }
    }

    /// Clear only after decoding a usable response or a definitive rejection.
    /// A late response must never remove a subsequent generation's identity.
    public func finish() {
        Self.lock.withLock {
            let defaults = UserDefaults.standard
            guard var entries = defaults.dictionary(forKey: namespace) as? [String: String],
                  entries[fingerprint] == id else { return }
            entries.removeValue(forKey: fingerprint)
            if entries.isEmpty { defaults.removeObject(forKey: namespace) }
            else { defaults.set(entries, forKey: namespace) }
        }
    }
}
#endif
