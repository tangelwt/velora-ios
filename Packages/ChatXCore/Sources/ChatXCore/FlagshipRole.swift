import Foundation

/// Public identity is determined by the catalog, never by a display name or nickname.
public enum FlagshipRole: String, CaseIterable, Sendable {
    case vivienne, sua, odette

    public static let odettePublication = "ugc-78501ac1-8827-4525-9f75-54c48fbde564"

    public init?(catalogID: String) {
        switch catalogID {
        case "vivienne", "pub-vivienne": self = .vivienne
        case "sua", "pub-sua": self = .sua
        case Self.odettePublication, "pub-" + Self.odettePublication: self = .odette
        default: return nil
        }
    }

    public var spaceSpeakerName: String { rawValue.capitalized }

    /// Live replies in Space use the cast of the recorded story, even if
    /// a restored profile or a voice preview selected a different voice.
    public var spaceVoiceID: String {
        switch self {
        case .sua: "87e2073002bf449fb8f7ea46129b72c6" // Mina
        case .vivienne: "f7fe817b4b634c2cb763d240d95b1c2c" // Victoria
        case .odette: "e3cd384158934cc9a01029cd7d278634" // Laura
        }
    }

    public var storyID: String {
        switch self {
        case .vivienne: "vivienne_217"
        case .sua: "sua_217"
        case .odette: "odette_last_minute"
        }
    }

    public var cacheKey: String {
        switch self {
        case .vivienne: "velora.vivienne.217.v1"
        case .sua: "velora.sua.217.v1"
        case .odette: "velora.odette.last-minute.v1"
        }
    }

    public var signalName: String {
        switch self {
        case .vivienne: "Three knocks"
        case .sua: "Three taps on the hairpin"
        case .odette: "Two taps on the watch"
        }
    }

    var signalAliases: Set<String> {
        switch self {
        case .vivienne: ["knock knock knock", "knock. knock. knock", "敲三下", "咚咚咚", "叩叩叩"]
        case .sua: ["敲三下发夹", "轻敲三下发夹", "敲三下髮夾", "发夹敲三下", "half a beat", "half beat", "leave half a beat", "three taps on the hairpin", "留半拍", "半拍", "摸三下发夹", "摸三下髮夾", "摸三下幸运发夹", "摸三下幸運髮夾"]
        case .odette: ["tap the watch twice", "two taps", "轻碰两下表盘", "輕碰兩下錶盤", "碰两下表盘", "碰兩下錶盤", "敲两下表盘", "敲兩下錶盤"]
        }
    }

    public func boundaryValue(_ boundary: SharedStory.Boundary) -> String {
        switch (self, boundary) {
        case (.vivienne, _): boundary.memoryValue
        case (.sua, .shared): "We can leave half a beat for each other, even on stage."
        case (.sua, .afterClosing): "Keep our half beat for quiet nights offstage."
        case (.odette, .shared): "Either of us can stop the clock, even in a full gym."
        case (.odette, .afterClosing): "Save our minute for quiet nights alone."
        }
    }

    public func choiceName(_ branch: SharedStory.Branch) -> String {
        switch (self, branch) {
        case (.vivienne, .duringService): "Vivienne’s return to the stage"
        case (.vivienne, .afterClosing): "Vivienne’s first private performance"
        case (.sua, .duringService): "Sua’s half beat in the encore"
        case (.sua, .afterClosing): "Sua’s unrecorded encore"
        case (.odette, .duringService): "Odette paused the arena countdown"
        case (.odette, .afterClosing): "Odette turned off the livestream"
        }
    }

    public var dateName: String {
        switch self {
        case .vivienne: "The last drink at 2:17 A.M."
        case .sua: "The last song in the practice room"
        case .odette: "The night she handed me the stopwatch"
        }
    }
}

public extension CompanionProfile {
    var flagship: FlagshipRole? {
        // Odette is a UGC publication promoted to flagship (owner decision):
        // her canonical publication id qualifies however the profile was
        // materialised — catalog, community, owned or locally restored
        // copies may carry isUserCreated / non-official flags that must not
        // demote her to an ordinary character with no space entry.
        if FlagshipRole(catalogID: id) == .odette { return .odette }
        if case let .published(_, slug, _) = publishState, slug == FlagshipRole.odettePublication {
            return .odette
        }
        guard !isUserCreated, isOfficial, let role = FlagshipRole(catalogID: id) else { return nil }
        return role
    }
}

public enum FlagshipPortrait: String, CaseIterable, Sendable {
    case jealous, affectionate, night, familiar

    public static func candidates(emotion: String?, localHour: Int, hasRelationship: Bool) -> [Self] {
        var results: [Self] = []
        switch emotion {
        case "jealous", "annoyed": results.append(.jealous)
        case "affectionate", "teasing", "missing": results.append(.affectionate)
        default: break
        }
        if localHour >= 22 || localHour < 7 { results.append(.night) }
        if hasRelationship { results.append(.familiar) }
        return results
    }

    public static func photo(in photos: [String: String], emotion: String?, localHour: Int, hasRelationship: Bool) -> URL? {
        for key in candidates(emotion: emotion, localHour: localHour, hasRelationship: hasRelationship) {
            if let path = photos[key.rawValue], let url = URL(string: path),
               url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil {
                return url
            }
        }
        return nil
    }
}

extension FlagshipRole {
    /// The opening and every sequel share one bundled score per character.
    public var spaceSoundtrack: String {
        switch self {
        case .sua: "bundle:space-kpop.m4a"
        case .vivienne: "bundle:space-jazz.m4a"
        case .odette: "bundle:space-gym.m4a"
        }
    }
}
