import Foundation

/// One small pilot. No timer, subscription or message quota gates a chapter.
/// Persist only milestone dates, flags and an opaque reference to a live memory.
public struct SpaceRelationship: Codable, Equatable, Sendable {
    public enum Chapter: String, Codable, Sendable {
        case key = "vivienne-key", monday = "vivienne-monday"
        public init?(role: FlagshipRole, episodeID: String) {
            guard role == .vivienne else { return nil }
            switch episodeID {
            case "vivienne-the-useless-key": self = .key
            case "vivienne-mondays-are-mine": self = .monday
            default: self.init(rawValue: episodeID)
            }
        }

        /// Studio creates slugs from English titles. Existing direct uploads
        /// used short ids. Keep progress/version URLs attached to the actual
        /// package; never show a duplicate invite or match a similarly named draft.
        public static func preferredIDs(role: FlagshipRole, ids: [String]) -> Set<String> {
            var chapters = Set<Chapter>()
            return Set(ids.filter { id in
                guard let chapter = Chapter(role: role, episodeID: id) else { return true }
                return chapters.insert(chapter).inserted
            })
        }
    }

    /// Copy is chosen from the surviving memory, not from the initial tap.
    public static func keyInvitation(signal: StorySpaceAct.Action?, zh: Bool) -> String? {
        switch signal {
        case .miss: return zh ? "敲三下。我在。酒窖里有把开不了门的旧钥匙，陪我看看？" :
            "Three knocks. I’m here. Help me find a use for a key that opens nothing?"
        case .stay: return zh ? "那晚你让我留下。今晚换我问你，陪我给旧钥匙找个家吗？" :
            "You asked me to stay. My turn. Stay and help me find a home for an old key?"
        case .tomorrow: return zh ? "你的老座位还在。今天上面多了一把旧钥匙，猜猜看？" :
            "I saved your seat. There’s an old key on it tonight. Any guesses?"
        default: return nil
        }
    }

    public enum Event: String, Sendable {
        case firstFinished = "space_first_complete"
        case keyOpened = "space_second_open"
        case keyFinished = "space_second_complete"
        case mondayOpened = "space_third_open"
        case mondayFinished = "space_third_complete"
        case daySeven = "space_d7_chat"
        case keyDeclined = "space_second_later"
        case mondayDeclined = "space_third_later"
        case keyAsked = "space_key_asked"
        case keyCallback = "space_key_callback"
    }

    public private(set) var firstFinished: Date?
    public private(set) var keyFinished = false
    public private(set) var mondayFinished = false
    public private(set) var keyMemoryID: UUID?
    private var skipped = Set<Chapter>()
    private var opened = Set<Chapter>()
    private var countedD7 = false
    private var promptedAt: Date?
    private var lastEcho: Date?
    private var usedCallback = false

    public init() {}

    public mutating func finishOpening(at date: Date) -> Event? {
        guard firstFinished == nil else { return nil }
        firstFinished = date
        return .firstFinished
    }

    public func available(_ chapter: Chapter, openingComplete: Bool, chat: Bool) -> Bool {
        guard openingComplete else { return false }
        if chat && skipped.contains(chapter) { return false }
        switch chapter {
        case .key: return !chat || !keyFinished
        case .monday: return keyFinished && (!chat || !mondayFinished)
        }
    }

    public mutating func rekey(_ ids: [UUID: UUID]) {
        if let keyMemoryID, let replacement = ids[keyMemoryID] { self.keyMemoryID = replacement }
    }

    @discardableResult
    public mutating func decline(_ chapter: Chapter) -> Event? {
        guard skipped.insert(chapter).inserted, firstFinished != nil else { return nil }
        return chapter == .key ? .keyDeclined : .mondayDeclined
    }

    /// Historical first-act saves can play too, but must not inflate a new cohort.
    public mutating func didOpen(_ chapter: Chapter) -> Event? {
        guard chapter == .key || keyFinished, opened.insert(chapter).inserted,
              firstFinished != nil else { return nil }
        return chapter == .key ? .keyOpened : .mondayOpened
    }

    public mutating func complete(_ chapter: Chapter, memoryID: UUID?) -> Event? {
        guard opened.contains(chapter) else { return nil }
        switch chapter {
        case .key:
            // A replay that saves no new choice (nil) must not drop the
            // reference to the surviving key memory; the third chapter's
            // invitation and the chat echo resolve through it.
            if let memoryID { keyMemoryID = memoryID }
            guard !keyFinished else { return nil }
            keyFinished = true
            return firstFinished == nil ? nil : .keyFinished
        case .monday:
            guard keyFinished, !mondayFinished else { return nil }
            mondayFinished = true
            return firstFinished == nil ? nil : .mondayFinished
        }
    }

    /// Attribute follow-up messages to the same push/reply for 30 minutes.
    /// This affects reporting only; it never changes a character's response.
    public mutating func recordPrompt(at date: Date) {
        guard firstFinished != nil, !countedD7 else { return }
        promptedAt = max(date, promptedAt ?? date)
    }

    /// Rolling 24h windows, day zero = first completion. The app calls
    /// this only after a successful user-initiated text turn.
    public mutating func chat(at date: Date, prompted: Bool) -> Event? {
        if prompted { recordPrompt(at: date) }
        guard !countedD7, let firstFinished,
              promptedAt.map({ date.timeIntervalSince($0) >= 1_800 }) ?? true,
              (604800..<691200).contains(date.timeIntervalSince(firstFinished)) else { return nil }
        countedD7 = true
        return .daySeven
    }

    /// Resolve from the currently visible memory, never a stale choice ID or
    /// the episode's ordering. Unknown/edited copy falls back to ordinary chat.
    public enum Place: Sendable {
        case door, photo, luck
        public func invitation(zh: Bool) -> String {
            switch self {
            case .door: return zh ? "门里那把钥匙响了一下。今天我休息，陪我去花市吗？" :
                "Our key tapped the door as I left. It’s my day off. Flower market?"
            case .photo: return zh ? "旧钥匙还跟照片放在一起。今天，陪我去拍张新的吗？" :
                "The key’s safe with our photo. Come take a new one with me today?"
            case .luck: return zh ? "今天休息，我也踮脚碰了碰钥匙，讨个彩头。陪我走走吗？" :
                "I touched our key for luck, even on my day off. Walk with me?"
            }
        }
        public init?(value: String) {
            // The saved layer is a summary of permitted choices in answer
            // order. Only the final, complete clause may denote the old key.
            let last = value.components(separatedBy: "; ").last
            switch last {
            case "Inside the front door. She made it in.", "挂在正门里面。她终于进来了。": self = .door
            case "With the photo. I’d like this story to stay ours.", "跟照片放一起。这个故事我想私藏。": self = .photo
            case "Hang it up high. Touch it for luck at opening.", "挂高点，开门就能碰一下讨个彩头。": self = .luck
            default: return nil
            }
        }

        public func line(zh: Bool) -> String {
            switch self {
            case .door: return zh ? "那把旧钥匙还挂在门里侧。今天一推门，它轻轻响了一下。" :
                "It’s just inside the front door. I heard it tap the wood when I opened up today."
            case .photo: return zh ? "旧钥匙跟那张照片放在一起。我没给别人看，答应过你的。" :
                "It’s tucked behind the photo. I haven’t shown anyone. You wanted that story to be ours."
            case .luck: return zh ? "旧钥匙挂得高高的。今天开门前，我又踮脚碰了碰，讨个彩头。" :
                "Still up high. I stood on tiptoe to touch it for luck before I opened today."
            }
        }
    }

    /// Only unambiguous short turns. Never replace an unrelated request,
    /// disclosure or long message with a scripted answer.
    public mutating func echo(_ text: String, memory: CompanionMemory?, at date: Date)
        -> (Event, String)? {
        guard keyFinished, keyMemoryID != nil, let memory, memory.kind == .choice,
              let place = Place(value: memory.value) else { return nil }
        let cue = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "？?。.!！")))
        let zh = cue.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
        let ask = ["where's the old key", "where did you put the key", "where did you put our key", "where is that old key", "where's our key",
                   "what happened to the useless key", "do you still have that key", "where is the old key",
                   "那把钥匙呢", "那把旧钥匙呢", "钥匙在哪", "那把钥匙放哪了", "旧钥匙呢", "那把钥匙在哪", "钥匙放哪了", "你还留着那把钥匙吗"].contains(cue)
        if ask {
            guard lastEcho.map({ date.timeIntervalSince($0) >= 60 }) ?? true else { return nil }
        } else {
            guard !usedCallback, lastEcho == nil,
                  ["just walked past the bar", "i walked past your bar", "刚路过你的酒吧", "刚从你店门口经过"].contains(cue)
            else { return nil }
            usedCallback = true
        }
        lastEcho = date
        let lead = ask ? "" : (zh ? "下次路过，敲敲门吧。" :
            "Knock next time. Remember that old key? ")
        return (ask ? .keyAsked : .keyCallback, lead + place.line(zh: zh))
    }
}

extension SpaceEpisodeProgress {
    /// Fail closed if the signal was skipped, unmarked, truncated, or the
    /// stored summary no longer agrees with the final choice of this run.
    public func keyPlace(in memory: CompanionMemory) -> SpaceRelationship.Place? {
        guard isCompleted, memory.kind == .choice, let signal = choices.last,
              signal.nodeId == "signal", let value = signal.memory,
              let place = SpaceRelationship.Place(value: value),
              SpaceRelationship.Place(value: memory.value) == place else { return nil }
        return place
    }
}

extension SpaceRelationship {
    mutating func absorb(_ other: Self) {
        firstFinished = [firstFinished, other.firstFinished].compactMap { $0 }.min()
        keyFinished = keyFinished || other.keyFinished
        mondayFinished = mondayFinished || other.mondayFinished
        keyMemoryID = keyMemoryID ?? other.keyMemoryID
        skipped.formUnion(other.skipped)
        opened.formUnion(other.opened)
        countedD7 = countedD7 || other.countedD7
        promptedAt = [promptedAt, other.promptedAt].compactMap { $0 }.max()
        lastEcho = [lastEcho, other.lastEcho].compactMap { $0 }.max()
        usedCallback = usedCallback || other.usedCallback
    }
}
