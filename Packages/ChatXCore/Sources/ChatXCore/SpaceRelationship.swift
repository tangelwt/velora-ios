import Foundation

/// One small pilot. No timer, subscription or message quota gates a chapter.
/// Persist only milestone dates, flags and an opaque reference to a live memory.
public struct SpaceRelationship: Codable, Equatable, Sendable {
    public enum Chapter: String, Codable, Sendable {
        case key = "vivienne-key", monday = "vivienne-monday"
        public init?(role: FlagshipRole, episodeID: String) {
            guard role == .vivienne else { return nil }
            self.init(rawValue: episodeID)
        }
    }

    public enum Event: String, Sendable {
        case firstFinished = "space_first_complete"
        case keyOpened = "space_second_open"
        case keyFinished = "space_second_complete"
        case mondayOpened = "space_third_open"
        case mondayFinished = "space_third_complete"
        case daySeven = "space_d7_chat"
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

    public mutating func decline(_ chapter: Chapter) { skipped.insert(chapter) }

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
            keyMemoryID = memoryID
            guard !keyFinished else { return nil }
            keyFinished = true
            return firstFinished == nil ? nil : .keyFinished
        case .monday:
            guard keyFinished, !mondayFinished else { return nil }
            mondayFinished = true
            return firstFinished == nil ? nil : .mondayFinished
        }
    }

    /// Rolling 24h windows, day zero = first completion. The app calls
    /// this only after a successful user-initiated text turn.
    public mutating func chat(at date: Date, prompted: Bool) -> Event? {
        guard !prompted, !countedD7, let firstFinished,
              (604800..<691200).contains(date.timeIntervalSince(firstFinished)) else { return nil }
        countedD7 = true
        return .daySeven
    }

    /// Resolve from the currently visible memory, never a stale choice ID or
    /// the episode's ordering. Unknown/edited copy falls back to ordinary chat.
    public enum Place: Sendable {
        case door, photo, luck
        public init?(value: String) {
            switch value {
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
        let ask = ["where's the old key", "where did you put the key", "where's our key",
                   "what happened to the useless key", "do you still have that key", "where is the old key",
                   "那把钥匙呢", "旧钥匙呢", "那把钥匙在哪", "钥匙放哪了", "你还留着那把钥匙吗"].contains(cue)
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
    public var rememberedChoices: [Choice] {
        choices.filter { !($0.memory?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
    }
}
