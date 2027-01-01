import Foundation

/// One validated, localizable act. Remote JSON and the bundled fallback use the same schema.
public struct StorySpaceAct: Codable, Sendable {
    public struct Copy: Codable, Sendable {
        public let en: String
        public let zh: String
        public init(en: String, zh: String) {
            self.en = en
            self.zh = zh
        }
        public func text(chinese: Bool) -> String { chinese ? zh : en }
        var valid: Bool { [en, zh].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains(where: \.isNewline) } }
    }

    public struct Mix: Codable, Sendable {
        public let bgm: String?
        public let volume: Double?
        public let duckRatio: Double?
        public init(bgm: String?, volume: Double?, duckRatio: Double?) {
            self.bgm = bgm
            self.volume = volume
            self.duckRatio = duckRatio
        }
        public func gain(speaking: Bool) -> Float {
            let base = min(1, max(0, volume ?? 0.16))
            return Float(speaking ? base * min(1, max(0, duckRatio ?? 0.22)) : base)
        }
    }

    public struct Layers: Codable, Sendable {
        public let background: String?
        public let person: String?
    }

    public enum Stage: String, Codable, Sendable {
        case opening, moment, interlude, confession, signal, echo, ending
    }

    public enum Action: String, Codable, Sendable {
        case say, miss, stay, tomorrow

        public var preset: SharedStory.SignalOption? {
            switch self {
            case .miss: .miss
            case .stay: .stay
            case .tomorrow: .tomorrow
            default: nil
            }
        }
    }

    public struct Option: Codable, Sendable, Identifiable {
        public let id: String
        public let text: Copy
        public let action: Action
        public let next: String
        public let reply: Copy?
        public init(id: String, text: Copy, action: Action, next: String, reply: Copy?) {
            self.id = id
            self.text = text
            self.action = action
            self.next = next
            self.reply = reply
        }
    }

    public struct Node: Codable, Sendable, Identifiable {
        public let id: String
        public let stage: Stage
        /// For the art team only. Never feed production notes to the model or display them.
        public let shotNote: String
        public let autoNext: String?
        public let handoff: Copy?
        public let scene: Copy
        public let lines: [Copy]
        public let options: [Option]
        public let background: String?
        public let fallbackAsset: String?
        public let layers: Layers?
        public let voice: String?
        public let video: String?
        public let camera: Bool?
        public let isSignal: Bool
        /// Spoken exactly at the transition. The signal is never copied into the checkpoint.
        public let echo: Copy?

        public init(id: String, stage: Stage, shotNote: String, autoNext: String?,
                    handoff: Copy?, scene: Copy, lines: [Copy], options: [Option],
                    background: String?, fallbackAsset: String?, layers: Layers?,
                    voice: String?, video: String?, camera: Bool?,
                    isSignal: Bool, echo: Copy?) {
            self.id = id
            self.stage = stage
            self.shotNote = shotNote
            self.autoNext = autoNext
            self.handoff = handoff
            self.scene = scene
            self.lines = lines
            self.options = options
            self.background = background
            self.fallbackAsset = fallbackAsset
            self.layers = layers
            self.voice = voice
            self.video = video
            self.camera = camera
            self.isSignal = isSignal
            self.echo = echo
        }

        /// End the story without turning the remaining input field into another question.
        public var playerOptions: [Option] {
            stage == .ending ? [] : options
        }

        public var endingNotice: Copy? {
            stage == .ending ? Copy(en: "End of episode", zh: "本篇已结束") : nil
        }

        public func spokenLines(chinese: Bool, immediateSignal: String? = nil) -> [String] {
            var result = lines.map { $0.text(chinese: chinese) }
            if let echo, let immediateSignal, !immediateSignal.isEmpty {
                result.insert(echo.text(chinese: chinese).replacingOccurrences(of: "{signal}", with: immediateSignal), at: 0)
            }
            return result
        }

        /// Lines shown when this node opens, and spoken as one prepared
        /// clip. A few bundled scripts reuse an answer as a line in the
        /// next question: keep the actual question, without repeating
        /// the answer. The joined text is the prepared-voice key, so
        /// playback and prefetch derive it here, never ad hoc — playing
        /// only the last line left the earlier lines silent, because no
        /// single-line clip exists for them (owner 2027-01-01).
        public func presentedLines(chinese: Bool, previousReply: String? = nil) -> [String] {
            let result = lines.map { $0.text(chinese: chinese) }
            guard let previousReply, result.count > 1 else { return result }
            let unique = result.filter { $0 != previousReply }
            return unique.isEmpty ? result : unique
        }

        public func spokenText(chinese: Bool, previousReply: String? = nil) -> String {
            presentedLines(chinese: chinese, previousReply: previousReply)
                .joined(separator: "\n")
        }
    }

    public static let currentVersion = 2
    public let title: Copy
    public let invitation: Copy
    public let hook: Copy
    public let signature: Copy
    public let callback: Copy
    public let choiceSubject: Copy
    public let storyID: String
    public let version: Int
    public let start: String
    public let mix: Mix?
    public let nodes: [Node]

    /// Bundled acts decode and validate strictly; remote episodes are
    /// validated by their own schema and mapped onto this player model
    /// (`SpaceEpisode.makeAct`), so construction is public.
    public init(title: Copy, invitation: Copy, hook: Copy, signature: Copy,
                callback: Copy, choiceSubject: Copy, storyID: String,
                version: Int, start: String, mix: Mix?, nodes: [Node]) {
        self.title = title
        self.invitation = invitation
        self.hook = hook
        self.signature = signature
        self.callback = callback
        self.choiceSubject = choiceSubject
        self.storyID = storyID
        self.version = version
        self.start = start
        self.mix = mix
        self.nodes = nodes
    }

    public enum ConfigError: Error { case invalidAct, missingAct }

    public static func load(for role: FlagshipRole, override: Data? = nil) throws -> Self {
        if let override, let act = try? decode(override, for: role) { return act }
        guard let url = Bundle.module.url(forResource: role.storyID, withExtension: "json") else {
            throw ConfigError.missingAct
        }
        return try decode(Data(contentsOf: url), for: role)
    }

    public static func decode(_ data: Data, for role: FlagshipRole) throws -> Self {
        let act = try JSONDecoder().decode(Self.self, from: data)
        guard act.storyID == role.storyID, act.version == currentVersion, act.isValid else { throw ConfigError.invalidAct }
        return act
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// Old saves can still point at the removed auto scenes. Map those
    /// onto the question that follows, so reopening never lands on a
    /// missing node and flash-closes the space.
    public func resume(_ story: SharedStory, position: String?) -> Node? {
        let saved = playableNode(position)
        if story.completedAt != nil { return nodes.first { $0.stage == .ending } }
        if story.signalChosenAt != nil {
            if let saved, saved.stage == .ending { return saved }
            return nodes.first { $0.stage == .ending }
        }
        if let saved, saved.stage != .ending { return saved }
        return node(start)
    }

    /// The signal step persists the earlier answer as a memory. A migrated
    /// checkpoint with a missing/retired answer must let the user choose it
    /// again instead of failing on every signal. Never rewind a finished act.
    public func resume(_ story: SharedStory, position: String?, replyID: String?) -> Node? {
        let saved = resume(story, position: position)
        guard saved?.isSignal == true,
              let question = nodes.first(where: { $0.stage == .confession }),
              !question.options.contains(where: { $0.id == replyID }) else { return saved }
        return question
    }

    private func playableNode(_ position: String?) -> Node? {
        guard let position else { return nil }
        if let exact = node(position) { return exact }
        switch position {
        case "knocks": return node("trust")
        case "answer": return nodes.first { $0.stage == .ending }
        default: return nil
        }
    }

    public func option(_ id: String, at sourceID: String) -> Option? {
        node(sourceID)?.options.first { $0.id == id }
    }

    /// Migration only. Current saves carry the action, independent of locale or edits.
    public func legacySignalAction(_ value: String) -> Action? {
        let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let text = value.trimmingCharacters(in: trim)
        return nodes.first(where: \.isSignal)?.options.first { option in
            [option.text.en, option.text.zh].contains { $0.trimmingCharacters(in: trim) == text }
        }?.action
    }

    public static func stayEnding(role: FlagshipRole, chinese: Bool) -> [String]? {
        switch role {
        case .vivienne:
            return chinese ? ["上来吧。灯我留着。", "今晚不用再隔着吧台说话。"]
                : ["Come up. I left the lamp on.", "No more talking across the bar tonight."]
        case .odette:
            return chinese ? ["门锁了。秒表在你手里。", "这一分钟，你说了算。"]
                : ["Door's locked. The watch is in your hand.", "This minute, you call it."]
        case .sua: return nil
        }
    }

    public var closingEvent: String { "space.\(storyID).v\(version).closing" }

    public static func shortSignal(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 20, !raw.contains(where: \.isNewline) else { return nil }
        return text
    }

    public static func secureURL(_ path: String?) -> URL? {
        guard let path, let url = URL(string: path), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private var isValid: Bool {
        guard [title, invitation, hook, signature, callback, choiceSubject].allSatisfy(\.valid),
              let first = node(start), first.stage == .opening, Set(nodes.map(\.id)).count == nodes.count,
              nodes.filter({ $0.stage == .ending }).count == 1,
              nodes.filter(\.isSignal).count == 1 else { return false }
        var reached: Set<String> = [start]
        var pending = [start]
        while let id = pending.popLast() {
            guard let source = node(id), !id.isEmpty, source.scene.valid, !source.lines.isEmpty,
                  !source.shotNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  source.lines.allSatisfy(\.valid), source.isSignal == (source.stage == .signal),
                  (source.handoff != nil) == (source.stage == .ending),
                  source.autoNext == nil, source.echo == nil,
                  Set(source.options.map(\.id)).count == source.options.count else { return false }
            if source.stage == .ending {
                guard source.handoff?.valid == true, source.options.isEmpty else { return false }
                continue
            }
            // One template for every character: a question and exactly three answers.
            guard [.opening, .moment, .confession, .signal].contains(source.stage),
                  source.options.count == 3 else { return false }
            if source.isSignal && Set(source.options.map(\.action)) != [.miss, .stay, .tomorrow] { return false }
            for option in source.options {
                guard let target = node(option.next), !option.id.isEmpty, option.text.valid,
                      option.reply?.valid == true else { return false }
                if source.isSignal {
                    guard target.stage == .ending,
                          Self.shortSignal(option.text.en) != nil, Self.shortSignal(option.text.zh) != nil else { return false }
                } else {
                    guard option.action == .say, target.stage != .ending, target.stage != .opening else { return false }
                }
                if reached.insert(target.id).inserted { pending.append(target.id) }
            }
        }
        return reached.count == nodes.count
    }
}


/// Snapshot the mode once when a player opens. A completed save belongs to
/// the original playthrough. Rewatching must not overwrite its choices,
/// repeat the closing message or undo the next episode recommendation.
public struct StorySpaceVisit: Sendable {
    public let nodeID: String
    public let isReplay: Bool

    public init(start: String, checkpoint: String?, completed: Bool) {
        isReplay = completed
        nodeID = completed ? start : (checkpoint ?? start)
    }

    public func record(_ write: () throws -> Void) rethrows {
        if !isReplay { try write() }
    }
}

/// A transient first chat turn. Only the destination conversation may claim it.
public struct SpaceChatHandoff: Identifiable, Sendable {
    public let id = UUID()
    public let account: String
    public let companionID: String
    public let text: String
    public let ending: String

    public init?(account: String, companionID: String, text: String, ending: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.account = account
        self.companionID = companionID
        self.text = trimmed
        self.ending = ending
    }

    public static func take(from pending: inout Self?, account: String, companionID: String) -> Self? {
        guard let turn = pending else { return nil }
        guard turn.account == account else { pending = nil; return nil }
        guard turn.companionID == companionID else { return nil }
        pending = nil
        return turn
    }
}
