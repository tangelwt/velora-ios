import Foundation

/// One validated, localizable act. Remote JSON and the bundled fallback use the same schema.
public struct StorySpaceAct: Codable, Sendable {
    public struct Copy: Codable, Sendable {
        public let en: String
        public let zh: String
        public func text(chinese: Bool) -> String { chinese ? zh : en }
        var valid: Bool { [en, zh].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains(where: \.isNewline) } }
    }

    public struct Mix: Codable, Sendable {
        public let bgm: String?
        public let volume: Double?
        public let duckRatio: Double?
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
        case opening, signal, route, boundary, ending
    }

    public enum Action: String, Codable, Sendable {
        case say, miss, stay, tomorrow, perform, privateShow, share, quiet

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
    }

    public struct Node: Codable, Sendable, Identifiable {
        public let id: String
        public let stage: Stage
        public let branch: SharedStory.Branch?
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

        public func spokenLines(chinese: Bool, immediateSignal: String? = nil) -> [String] {
            var result = lines.map { $0.text(chinese: chinese) }
            if let echo, let immediateSignal, !immediateSignal.isEmpty {
                result.insert(echo.text(chinese: chinese).replacingOccurrences(of: "{signal}", with: immediateSignal), at: 0)
            }
            return result
        }
    }

    public let storyID: String
    public let version: Int
    public let start: String
    public let mix: Mix?
    public let nodes: [Node]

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
        guard act.storyID == role.storyID, act.version == 1, act.isValid else { throw ConfigError.invalidAct }
        return act
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// The existing story remains authoritative if an update, interruption or older
    /// app leaves the optional UI position out of sync with a committed choice.
    public func resume(_ story: SharedStory, position: String?) -> Node? {
        let stage: Stage
        if story.completedAt != nil { stage = .ending }
        else if story.branch != nil { stage = .boundary }
        else if story.signalChosenAt != nil { stage = .route }
        else if let position, let saved = node(position), saved.isSignal { return saved }
        else { return node(start) }
        if let position, let saved = node(position), saved.stage == stage, saved.branch == story.branch { return saved }
        return nodes.first { $0.stage == stage && $0.branch == story.branch }
    }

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
        guard node(start)?.stage == .opening, Set(nodes.map(\.id)).count == nodes.count else { return false }
        var reached: Set<String> = [start]
        var pending = [start]
        while let id = pending.popLast() {
            guard let source = node(id), !id.isEmpty, source.scene.valid, !source.lines.isEmpty,
                  source.lines.allSatisfy(\.valid), source.isSignal == (source.stage == .signal),
                  (source.branch != nil) == (source.stage == .boundary || source.stage == .ending),
                  Set(source.options.map(\.id)).count == source.options.count else { return false }
            if source.stage == .ending {
                guard source.options.isEmpty else { return false }
                continue
            }
            guard (2...3).contains(source.options.count) else { return false }
            let actions = Set(source.options.map(\.action))
            if source.stage == .route {
                guard actions == [.perform, .privateShow], let echo = source.echo, echo.valid,
                      [echo.en, echo.zh].allSatisfy({ $0.components(separatedBy: "{signal}").count == 2 }) else { return false }
            }
            if source.stage == .boundary && actions != [.share, .quiet] { return false }
            for option in source.options {
                guard let target = node(option.next), !option.id.isEmpty, option.text.valid,
                      option.reply?.valid != false else { return false }
                switch source.stage {
                case .opening:
                    guard option.action == .say, target.isSignal else { return false }
                case .signal:
                    guard option.action.preset != nil, target.stage == .route,
                          option.next == source.options.first?.next,
                          Self.shortSignal(option.text.en) != nil, Self.shortSignal(option.text.zh) != nil else { return false }
                case .route:
                    guard target.stage == .boundary,
                          target.branch == (option.action == .perform ? .duringService : .afterClosing) else { return false }
                case .boundary:
                    guard target.stage == .ending, target.branch == source.branch else { return false }
                case .ending: return false
                }
                if reached.insert(target.id).inserted { pending.append(target.id) }
            }
        }
        return reached.count == nodes.count
    }
}
