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
    public func next(excluding current: String? = nil) -> Episode? {
        guard openingFinished else { return nil }
        var newest: (Episode, Date)?
        var unread: Episode?
        for item in episodes where item.summary.episodeId != current {
            switch item.status {
            case .finished: continue
            case .reading(let date):
                if date > (newest?.1 ?? .distantPast) { newest = (item, date) }
            case .unread:
                if unread == nil { unread = item }
            }
        }
        return newest?.0 ?? unread
    }
}
