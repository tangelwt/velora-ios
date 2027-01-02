import Foundation

/// Only editorial data and existing capabilities. No URLs, prices, actions or executable content.
public struct SpaceControls: Decodable, Equatable, Sendable {
    public struct Pick: Decodable, Equatable, Sendable {
        public let episodeId: String
        public let coverNodeId: String
    }
    public struct Settings: Decodable, Equatable, Sendable {
        public let paused: [String]
        public let rollout: Int
        public let order: [String]
        public let featured: [String: Pick]
        public let notice: [String: String]
        public let promotion: [String: String]

        public static let standard = Settings(paused: [], rollout: 100,
            order: FlagshipRole.allCases.map(\.rawValue), featured: [:], notice: [:], promotion: [:])
        public var episodesEnabled: Bool { !paused.contains("episodes") }
        public var downloadsEnabled: Bool { episodesEnabled && !paused.contains("downloads") }
        public var invitationsEnabled: Bool { !paused.contains("invitations") }
        public var roles: [FlagshipRole] { order.compactMap(FlagshipRole.init(rawValue:)) }

        public func pick(_ role: FlagshipRole) -> Pick? {
            episodesEnabled ? featured[role.rawValue] : nil
        }

        public func localized(_ copy: [String: String], locale: Locale) -> String? {
            let language = locale.language
            var key = language.languageCode?.identifier ?? "en"
            if key == "zh" { key = language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans" }
            if key == "pt" { key = "pt-BR" }
            for candidate in [key, "en"] {
                if let value = copy[candidate]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty { return value }
            }
            return nil
        }
    }

    public let catalogueTag: String?
    public let schema: Int
    public let revision: Int
    public let config: Settings

    /// The random bucket stays on this installation and never travels to the gateway.
    /// Stopping features is independent of editorial rollout.
    public func effective(bucket: Int) -> Settings {
        guard (0..<config.rollout).contains(bucket) else {
            return Settings(paused: config.paused, rollout: config.rollout, order: Settings.standard.order,
                            featured: [:], notice: [:], promotion: [:])
        }
        return config
    }

    public static func decode(_ data: Data, minimumRevision: Int = 0) -> SpaceControls? {
        struct Envelope: Decodable { let code: Int; let data: SpaceControls }
        guard data.count <= 32_768, let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.code == 0 else { return nil }
        let snapshot = envelope.data
        let config = snapshot.config
        let allowed = Set(Settings.standard.order)
        guard snapshot.schema == 1, snapshot.revision >= minimumRevision,
              (snapshot.catalogueTag?.utf8.count ?? 0) <= 64,
              (0...100).contains(config.rollout), Set(config.order) == allowed,
              config.order.count == allowed.count,
              Set(config.paused).isSubset(of: ["episodes", "downloads", "invitations"]),
              Set(config.featured.keys).isSubset(of: allowed) else { return nil }
        for pick in config.featured.values {
            guard !pick.episodeId.isEmpty, pick.episodeId.utf8.count <= 80, pick.coverNodeId.utf8.count <= 80,
                  (pick.episodeId + pick.coverNodeId).allSatisfy({ "abcdefghijklmnopqrstuvwxyz0123456789_-".contains($0) })
            else { return nil }
        }
        for copy in [config.notice, config.promotion] {
            for (key, text) in copy {
                guard ["en","zh-Hans","zh-Hant","es","ja","ko","pt-BR"].contains(key),
                      text.utf16.count <= 120, !text.contains("://"),
                      text.rangeOfCharacter(from: .controlCharacters.union(CharacterSet(charactersIn: "<>"))) == nil
                else { return nil }
            }
        }
        return snapshot
    }
}
