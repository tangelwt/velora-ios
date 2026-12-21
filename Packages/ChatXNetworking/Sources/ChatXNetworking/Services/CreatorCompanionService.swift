import Foundation

public protocol CreatorCompanionService: Sendable {
    func publicCompanions(limit: Int) async throws -> [PublicCompanionDTO]
    func ranking(limit: Int) async throws -> [PublicCompanionDTO]
    func rankingPage(limit: Int, cursor: String?) async throws -> PublicCompanionPage
    func discoverFeedPage(limit: Int, cursor: String?) async throws -> DiscoverFeedPage
    func recordDiscoverEvents(feedID: String, events: [DiscoverFeedEvent]) async throws
    func submit(_ request: CompanionSubmitRequest) async throws -> PublicCompanionDTO
    /// Creator-side delist: the character leaves the public pool but the
    /// server record survives (owner policy — public characters can be
    /// withdrawn, never hard-deleted).
    func unpublish(_ request: CompanionUnpublishRequest) async throws
    /// Characters this user adopted (chatted with) — served even after the
    /// creator delisted them, so existing relationships never break.
    func adoptedCompanions(userId: String) async throws -> AdoptedCompanions
    /// Delete this user's chatted relationship with a companion:
    /// server clears usage/relationship/memories and writes a tombstone
    /// so adopted/chatted lists (web + phone) drop it. Re-chatting
    /// clears the tombstone.
    func deleteChattedCompanion(companionId: String) async throws
    func report(_ request: CompanionReportRequest) async throws
    func blockCreator(creatorId: String, blocked: Bool) async throws
    /// Platform moderation (owner only): the server authorizes the caller's
    /// session against the owner Apple-ID allowlist — no admin secret is
    /// ever embedded in the app binary.
    func moderate(companionId: String, status: String, reason: String) async throws
}

/// Adopted (chatted) companions plus server tombstones: ids the user
/// deleted on another device (web-delete -> phone sync). Clients clear
/// local threads for deletedCompanionIDs; re-chatting clears the
/// tombstone server-side, so a revived character never appears here.
public struct AdoptedCompanions: Sendable {
    public let companions: [PublicCompanionDTO]
    public let deletedCompanionIDs: [String]

    public init(companions: [PublicCompanionDTO], deletedCompanionIDs: [String] = []) {
        self.companions = companions
        self.deletedCompanionIDs = deletedCompanionIDs
    }
}

public struct PublicCompanionPage: Sendable {
    public let companions: [PublicCompanionDTO]
    public let nextCursor: String?

    public init(companions: [PublicCompanionDTO], nextCursor: String?) {
        self.companions = companions
        self.nextCursor = nextCursor
    }
}

public extension CreatorCompanionService {
    func deleteChattedCompanion(companionId: String) async throws {}
    func initialDiscoverPage(limit: Int) async throws -> DiscoverInitialPage {
        do {
            return .server(try await discoverFeedPage(limit: limit, cursor: nil))
        } catch CreatorCompanionError.httpError(404) {
            return .legacy(try await rankingPage(limit: limit, cursor: nil))
        }
    }

    func discoverFeedPage(limit: Int, cursor: String?) async throws -> DiscoverFeedPage {
        throw CreatorCompanionError.httpError(404)
    }

    func recordDiscoverEvents(feedID: String, events: [DiscoverFeedEvent]) async throws {}

    // Test/demo services can supply their full catalog through ranking.
    func rankingPage(limit: Int, cursor: String?) async throws -> PublicCompanionPage {
        let offset = cursor.flatMap { Int($0) } ?? 0
        let size = max(1, limit)
        let all = try await ranking(limit: Int.max)
        guard offset >= 0 && offset <= all.count else { throw CreatorCompanionError.httpError(410) }
        let page = Array(all.dropFirst(offset).prefix(size))
        let end = offset + page.count
        return PublicCompanionPage(companions: page, nextCursor: end < all.count ? String(end) : nil)
    }
}

public enum CreatorCompanionError: Error, Sendable, Equatable {
    case httpError(Int)
    case invalidResponse
    case backend(String)
    case reviewTextTooLarge
}
