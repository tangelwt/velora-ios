import Foundation

/// Scene pictures the relationship reply may ask the space to show.
/// The model ends a line with `[shot:name]`. Unknown or early shots are ignored.
public enum StoryShot: Sendable {
    public static let vivienne = [
        "arrival", "close", "near", "knocks", "trust", "meaning", "answer", "door", "boudoir"
    ]

    /// Odette's scene pictures live on the server (same set her config uses).
    public static let odette = [
        "arrival", "close", "trust", "meaning", "answer", "tomorrow"
    ]

    public static func allowed(role: FlagshipRole, stage: StorySpaceAct.Stage, stayed: Bool) -> [String] {
        if role == .odette {
            switch stage {
            case .opening: return ["arrival", "close"]
            case .moment: return ["close", "trust"]
            case .interlude: return ["close", "meaning"]
            case .confession: return ["trust", "close"]
            case .signal: return ["meaning", "trust"]
            case .echo: return ["answer", "meaning"]
            case .ending: return stayed ? ["tomorrow", "answer"] : ["tomorrow"]
            }
        }
        guard role == .vivienne else { return [] }
        switch stage {
        case .opening: return ["arrival", "close"]
        case .moment: return ["close", "near", "knocks"]
        case .interlude: return ["knocks", "near"]
        case .confession: return ["trust", "close", "near"]
        case .signal: return ["meaning", "knocks", "near"]
        case .echo: return ["answer", "near", "knocks"]
        case .ending: return stayed ? ["boudoir", "near", "door"] : ["door", "near"]
        }
    }

    public static func fallback(role: FlagshipRole, nodeID: String, stayed: Bool) -> String? {
        if role == .odette { return odette.contains(nodeID) ? nodeID : nil }
        guard role == .vivienne else { return nil }
        if nodeID == "tomorrow" { return stayed ? "boudoir" : "door" }
        let known = ["arrival", "close", "knocks", "trust", "meaning", "answer"]
        return known.contains(nodeID) ? nodeID : nil
    }

    public static func reference(role: FlagshipRole, shot: String) -> String? {
        if role == .odette, odette.contains(shot) {
            return "https://www.velora.black/portraits/story/odette-\(shot).jpg"
        }
        guard role == .vivienne, vivienne.contains(shot) else { return nil }
        return "bundle:vivienne-\(shot).jpg"
    }

    /// Pull the last `[shot:name]` off a model reply. The spoken line never keeps the tag.
    public static func parse(_ raw: String) -> (text: String, shot: String?) {
        let pattern = try! NSRegularExpression(pattern: #"\[shot:([a-z]+)\]"#, options: .caseInsensitive)
        let range = NSRange(raw.startIndex..., in: raw)
        let matches = pattern.matches(in: raw, range: range)
        let shot = matches.last.flatMap { match -> String? in
            guard let shotRange = Range(match.range(at: 1), in: raw) else { return nil }
            return String(raw[shotRange]).lowercased()
        }
        let stripped = pattern.stringByReplacingMatches(in: raw, range: range, withTemplate: "")
        let text = stripped.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, shot)
    }

    public static func accepted(_ shot: String?, allowed: [String]) -> String? {
        guard let shot, allowed.contains(shot) else { return nil }
        return shot
    }
}

extension StoryShot {
    /// Which picture a scene shows. A remote episode always shows its
    /// own published scene image — the bundled acts' legacy shots
    /// (arrival/close/… on the server or in the bundle) must never
    /// cover a remote scene just because a remote node reuses a
    /// bundled node id, which is how twelve of the eighteen preview
    /// episodes opened on the old picture. Legacy shots, including
    /// the stay-ending boudoir shot, belong to the bundled acts only.
    public static func portraitReference(remoteEpisode: Bool,
                                         sceneBackground: String?,
                                         shotReference: String?,
                                         stayEndingReference: String?) -> String? {
        if remoteEpisode { return sceneBackground }
        return shotReference ?? stayEndingReference ?? sceneBackground
    }

    /// Shots a free-input reply may switch to. Remote episodes keep
    /// their published scene, so no shot is ever accepted there.
    public static func allowedShots(remoteEpisode: Bool, role: FlagshipRole,
                                    stage: StorySpaceAct.Stage, stayed: Bool) -> [String] {
        remoteEpisode ? [] : allowed(role: role, stage: stage, stayed: stayed)
    }
}

/// Each scene visit owns a fresh ticket. A late image/animation callback
/// from an earlier visit (including a replay of the same node) cannot start speech.
public struct StoryFrameGate: Sendable {
    public static let replyPause: Duration = .milliseconds(1200)
    public static let fadeSeconds = 0.35
    public private(set) var ticket = UUID()
    public private(set) var visible = false
    public init() {}

    public mutating func didDisplay(_ ticket: UUID) {
        guard ticket == self.ticket else { return }
        visible = true
    }

    public func presentation(active: Bool, covered: Bool) -> UUID? {
        visible && active && !covered ? ticket : nil
    }
}
