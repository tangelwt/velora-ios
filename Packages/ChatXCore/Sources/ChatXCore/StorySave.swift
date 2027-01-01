import Foundation

/// Codable layout of the original on-device pilot save.
public struct StorySave: Codable, Sendable {
    public var story: SharedStory
    public var visit: SharedStoryVisit?
    public var relationship: SpaceRelationship?
    public var spaceNode: String?
    public var spaceVersion: Int?
    public var replyID: String?
    public var replyChinese: Bool?
    public var typedChoice: String?
    public var signalAction: StorySpaceAct.Action?

    public init(story: SharedStory, visit: SharedStoryVisit? = nil, spaceVersion: Int? = nil) {
        self.story = story
        self.visit = visit
        self.spaceVersion = spaceVersion
    }

    private var stage: Int {
        if story.completedAt != nil { return 4 }
        if story.signalChosenAt != nil { return 3 }
        if replyID != nil || spaceNode != nil { return 2 }
        return story.startedAt == nil ? 0 : 1
    }

    /// Keep one coherent branch, union only monotonic milestones. Never
    /// turn two partial plays into a synthetic completion or a new event.
    public static func merge(suffix: String, existing: Data, incoming: Data) -> Data? {
        let decoder = JSONDecoder()
        if suffix.hasPrefix("spaceEpisode.progress.") {
            func valid(_ data: Data) -> SpaceEpisodeProgress? {
                guard let p = try? decoder.decode(SpaceEpisodeProgress.self, from: data),
                      let role = FlagshipRole(rawValue: p.role),
                      SpaceEpisodeProgress.storageKey(account: "x", role: role, episodeId: p.episodeId,
                                                      version: p.version) == "velora.account.x." + suffix else { return nil }
                return p
            }
            guard let guest = valid(incoming) else { return existing }
            guard let owner = valid(existing) else { return incoming }
            if owner.isCompleted != guest.isCompleted { return owner.isCompleted ? existing : incoming }
            return guest.updatedAt > owner.updatedAt ? incoming : existing
        }
        guard FlagshipRole.allCases.contains(where: {
            let key = String($0.cacheKey.dropFirst("velora.".count))
            return suffix == key || suffix == key + ".space2"
        }) else { return nil }
        guard let guest = try? decoder.decode(Self.self, from: incoming) else { return existing }
        guard let owner = try? decoder.decode(Self.self, from: existing) else { return incoming }
        guard owner.spaceVersion == guest.spaceVersion else {
            return (guest.spaceVersion ?? 0) > (owner.spaceVersion ?? 0) ? incoming : existing
        }
        var result = guest.stage > owner.stage ? guest : owner
        result.story.absorbActivity(owner.story)
        result.story.absorbActivity(guest.story)
        let visits = [owner.visit, guest.visit].compactMap { $0 }
        result.visit = visits.first(where: { $0.returnedAt != nil }) ?? visits.min { $0.exposedAt < $1.exposedAt }
        result.relationship = owner.relationship ?? guest.relationship
        if let extra = guest.relationship { result.relationship?.absorb(extra) }
        return (try? JSONEncoder().encode(result)) ?? existing
    }
}

public enum ChatDay {
    public static func utc(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return (c.year ?? 0) * 10000 + (c.month ?? 0) * 100 + (c.day ?? 0)
    }
}
