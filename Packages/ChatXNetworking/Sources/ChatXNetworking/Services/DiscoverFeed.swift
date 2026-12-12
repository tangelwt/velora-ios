import Foundation

public struct DiscoverFeedPage: Decodable, Sendable {
    public let feedID: String
    public let items: [DiscoverFeedItem]
    public let nextCursor: String?
    public let rotation: DiscoverFeedRotation?

    private enum CodingKeys: String, CodingKey {
        case feedID = "feed_id"
        case items
        case nextCursor = "next_cursor"
        case rotation
    }
}

public struct DiscoverFeedRotation: Decodable, Sendable {
    public let featuredID: String?
    public let showcaseIDs: [String]
    public let endsAt: Date

    private enum CodingKeys: String, CodingKey {
        case featuredID = "featured_id"
        case showcaseIDs = "showcase_ids"
        case endsAt = "ends_at"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        featuredID = try values.decodeIfPresent(String.self, forKey: .featuredID)
        showcaseIDs = try values.decode([String].self, forKey: .showcaseIDs)
        let value = try values.decode(String.self, forKey: .endsAt)
        guard let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value)) else {
            throw DecodingError.dataCorruptedError(
                forKey: .endsAt, in: values, debugDescription: "Expected an ISO 8601 rotation end time."
            )
        }
        endsAt = date
    }
}

public struct DiscoverFeedItem: Decodable, Sendable, Identifiable {
    public enum Slot: String, Decodable, Sendable {
        case hot, new, curated, ranked
    }

    public enum Reason: String, Sendable {
        case recentActivity = "recent_activity"
        case newlyPublished = "newly_published"
        case curated
    }

    public let id: String
    public let isOfficial: Bool
    public let slot: Slot
    public let reason: Reason?
    public let companion: PublicCompanionDTO?

    private enum CodingKeys: String, CodingKey {
        case id, slot, companion
        case isOfficial = "is_official"
        case reason = "reason_code"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        isOfficial = try values.decode(Bool.self, forKey: .isOfficial)
        slot = try values.decode(Slot.self, forKey: .slot)
        reason = try values.decodeIfPresent(String.self, forKey: .reason).flatMap(Reason.init(rawValue:))
        companion = try values.decodeIfPresent(PublicCompanionDTO.self, forKey: .companion)
    }
}

public struct DiscoverFeedSnapshot: Sendable {
    public let feedID: String
    public let rotation: DiscoverFeedRotation?
    public private(set) var items: [DiscoverFeedItem] = []
    public private(set) var nextCursor: String?
    private var seenIDs: Set<String> = []
    private var consumedCursors: Set<String> = []

    public init(page: DiscoverFeedPage) {
        feedID = page.feedID
        rotation = page.rotation
        nextCursor = page.nextCursor
        appendItems(page.items)
    }

    public mutating func append(_ page: DiscoverFeedPage, after cursor: String) throws {
        guard page.feedID == feedID, cursor == nextCursor,
              page.nextCursor != cursor,
              page.nextCursor.map({ !consumedCursors.contains($0) }) ?? true else {
            throw CreatorCompanionError.invalidResponse
        }
        consumedCursors.insert(cursor)
        appendItems(page.items)
        nextCursor = page.nextCursor
    }

    public mutating func remove(companionID: String) {
        seenIDs.insert(companionID)
        items.removeAll { $0.id == companionID }
    }

    private mutating func appendItems(_ incoming: [DiscoverFeedItem]) {
        for item in incoming where seenIDs.insert(item.id).inserted {
            items.append(item)
        }
    }
}

public enum DiscoverInitialPage: Sendable {
    case server(DiscoverFeedPage)
    case legacy(PublicCompanionPage)
}

public struct DiscoverFeedEvent: Encodable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case impression, open
        case chatStart = "chat_start"
    }

    public let companionID: String
    public let type: Kind

    public init(companionID: String, type: Kind) {
        self.companionID = companionID
        self.type = type
    }

    private enum CodingKeys: String, CodingKey {
        case companionID = "companion_id"
        case type
    }
}
