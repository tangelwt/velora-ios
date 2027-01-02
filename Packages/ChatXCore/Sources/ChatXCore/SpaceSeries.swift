import Foundation

/// One ordering for the ongoing series banner, player and episode directory.
/// The bundled opening is always available, even with no network or catalogue.
public struct SpaceSeries: Sendable {
    public enum Status: Equatable, Sendable {
        case unread
        case reading(Date)
        case finished
    }

    public struct Episode: Identifiable, Sendable {
        public let summary: SpaceEpisodeSummary
        public let status: Status
        public var id: String { summary.id }
    }

    /// A missing catalogue is not a recommendation to show the opening.
    /// Visibility controls loading, never which cover represents the story.
    public enum HomeBanner: Sendable {
        case portrait
        case resolving
        case episode(Episode)

        public init(openingFinished: Bool, shelf: SpaceSeries?, failed: Bool, hasPro: Bool, now: Date, preferredID: String? = nil) {
            guard openingFinished else { self = .portrait; return }
            guard let shelf, shelf.openingFinished else {
                self = failed ? .portrait : .resolving
                return
            }
            if let next = shelf.next(hasPro: hasPro, now: now, preferredID: preferredID) {
                self = .episode(next)
            } else {
                self = .portrait
            }
        }
    }

    public let openingFinished: Bool
    public let episodes: [Episode]

    public init(role: FlagshipRole, openingFinished: Bool, line: SpaceRelationship,
                published: [SpaceEpisodeSummary], status: (SpaceEpisodeSummary) -> Status) {
        self.openingFinished = openingFinished
        typealias Chapter = SpaceRelationship.Chapter
        var candidates = published.filter { $0.isListable && $0.flagshipRole == role }
        if candidates.allSatisfy({ $0.publishedAt != nil }) {
            candidates.sort { ($0.publishedAt ?? "") > ($1.publishedAt ?? "") }
        }
        var seen = Set<String>()
        var chapters = Set<Chapter>()
        var series: [Episode] = []
        var standalone: [Episode] = []
        for summary in candidates where seen.insert(summary.episodeId).inserted {
            guard let chapter = Chapter(role: role, episodeID: summary.episodeId) else {
                standalone.append(Episode(summary: summary, status: status(summary)))
                continue
            }
            // Declining a chat invitation never hides a chapter on the shelf.
            guard chapters.insert(chapter).inserted,
                  line.available(chapter, openingComplete: openingFinished, chat: false) else { continue }
            let done = chapter == .key ? line.keyFinished : line.mondayFinished
            let item = Episode(summary: summary, status: done ? .finished : status(summary))
            if chapter == .key { series.insert(item, at: 0) } else { series.append(item) }
        }
        episodes = series + standalone
    }

    /// Resume the most recent unfinished visit, then follow the narrative,
    /// then surface newly published standalones. Never loop back to the ending.
    public func next(excluding current: String? = nil, hasPro: Bool = true, now: Date = .now, preferredID: String? = nil) -> Episode? {
        guard openingFinished else { return nil }
        var newest: (Episode, Date)?
        var upcoming: Episode?
        var unread: Episode?
        for item in episodes where item.summary.episodeId != current {
            if item.status != .finished, item.summary.locked(hasPro: hasPro, at: now) {
                // Never let a new release hide a readable chapter. Prefer
                // the next free release to a permanent special.
                if upcoming == nil || (item.summary.spaceAccess?.releaseDate ?? .distantFuture)
                    < (upcoming?.summary.spaceAccess?.releaseDate ?? .distantFuture) {
                    upcoming = item
                }
                continue
            }
            switch item.status {
            case .finished: continue
            case .reading(let date):
                if date > (newest?.1 ?? .distantPast) { newest = (item, date) }
            case .unread:
                if unread == nil { unread = item }
            }
        }
        // An editor may reorder unread standalones only. A saved visit,
        // the next narrative chapter and all access checks take precedence.
        if let newest { return newest.0 }
        if let preferredID, let unread, let role = unread.summary.flagshipRole,
           SpaceRelationship.Chapter(role: role, episodeID: unread.summary.episodeId) == nil,
           let pick = episodes.first(where: {
               $0.summary.episodeId == preferredID && $0.summary.episodeId != current &&
               $0.status == .unread && !$0.summary.locked(hasPro: hasPro, at: now) &&
               SpaceRelationship.Chapter(role: role, episodeID: preferredID) == nil
           }) { return pick }
        return unread ?? upcoming
    }
}
