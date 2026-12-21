import Foundation

public struct VivienneStory: Codable, Equatable, Sendable {
    public static let id = "vivienne_217"
    public static let companionID = "vivienne"

    public enum Branch: String, Codable, CaseIterable, Sendable {
        case duringService = "during_service"
        case afterClosing = "after_closing"
    }

    public enum Boundary: String, Codable, CaseIterable, Sendable {
        case shared
        case afterClosing = "after_closing"

        public var memoryValue: String {
            switch self {
            case .shared: "We can use the signal even while the bar is open."
            case .afterClosing: "Keep the signal between us after closing."
            }
        }
    }

    public enum SignalOption: String, Sendable {
        case miss
        case stay
        case tomorrow
        case custom
    }

    public enum Echo: String, Sendable {
        case knock
        case callback
    }

    public let signalID: UUID
    public let choiceID: UUID
    public let dateID: UUID
    public private(set) var startedAt: Date?
    public private(set) var signalChosenAt: Date?
    public private(set) var branch: Branch?
    public private(set) var completedAt: Date?
    public private(set) var lastEchoAt: Date?
    public private(set) var callbackAt: Date?
    public private(set) var hasFollowedUp = false

    public init(signalID: UUID = UUID(), choiceID: UUID = UUID(), dateID: UUID = UUID()) {
        self.signalID = signalID
        self.choiceID = choiceID
        self.dateID = dateID
    }

    public var memoryIDs: Set<UUID> { [signalID, choiceID, dateID] }

    public mutating func start(at now: Date) { if startedAt == nil { startedAt = now } }

    public mutating func chooseSignal(at now: Date) {
        if startedAt != nil, branch == nil, signalChosenAt == nil { signalChosenAt = now }
    }

    @discardableResult
    public mutating func choose(_ branch: Branch) -> Bool {
        guard signalChosenAt != nil, self.branch == nil else { return false }
        self.branch = branch
        return true
    }

    @discardableResult
    public mutating func finish(at now: Date) -> Bool {
        guard branch != nil, completedAt == nil else { return false }
        completedAt = now
        return true
    }

    public static func signal(_ value: String) -> CompanionMemory? {
        guard value.count <= 80, !value.contains(where: \.isNewline) else { return nil }
        return CompanionMemory(kind: .signal, subject: "Three knocks", value: value)
    }

    public func echo(
        for text: String,
        memories: [UUID: CompanionMemory],
        now: Date,
        localHour: Int
    ) -> Echo? {
        guard let completedAt, completedAt <= now,
              let signal = memories[signalID], signal.kind == .signal,
              let choice = memories[choiceID], choice.kind == .choice,
              memories[dateID]?.kind == .date else { return nil }
        let message = Self.normalized(text)
        guard !message.isEmpty else { return nil }
        let editedSignal = Self.normalized(signal.subject)
        let standardSignal = Self.normalized("Three knocks")
        let isKnock = message == editedSignal || (editedSignal == standardSignal &&
            ["knock knock knock", "knock. knock. knock", "敲三下", "咚咚咚", "叩叩叩"].contains(message))
        if isKnock { return .knock }

        guard callbackAt == nil, now.timeIntervalSince(completedAt) >= 48 * 3_600,
              lastEchoAt.map({ now.timeIntervalSince($0) >= 24 * 3_600 }) ?? true,
              choice.value == Boundary.shared.memoryValue ||
                  (localHour < 7 && choice.value == Boundary.afterClosing.memoryValue) else { return nil }
        // Exact short phrases keep the automatic callback out of serious or
        // unrelated turns such as "I'm tired of everything" or photo requests.
        let cues: Set<String> = [
            "i'm tired", "im tired", "i'm tired today", "i'm so tired", "i'm exhausted",
            "long day", "it's been a long day", "i miss you", "i missed you", "can't sleep",
            "it's late", "it's late here", "今天好累", "我好累", "今天很累", "今天累了",
            "今天真累", "累了", "想你了", "我想你了", "睡不着", "睡不著", "夜深了"
        ]
        return cues.contains(message) ? .callback : nil
    }

    public mutating func recordEcho(_ echo: Echo, at now: Date) {
        lastEchoAt = now
        hasFollowedUp = false
        if echo == .callback { callbackAt = now }
    }

    public mutating func recordFollowUp(at now: Date) -> Bool {
        guard let lastEchoAt, !hasFollowedUp, now >= lastEchoAt,
              now.timeIntervalSince(lastEchoAt) <= 7 * 86_400 else { return false }
        hasFollowedUp = true
        return true
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
    }
}

/// An account enters the denominator when the profile or chat first opens.
/// The return window starts the next day, regardless of story completion.
public struct VivienneStoryVisit: Codable, Equatable, Sendable {
    public let exposedAt: Date
    public private(set) var returnedAt: Date?

    public init(exposedAt: Date) { self.exposedAt = exposedAt }

    public mutating func recordReturn(at now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(exposedAt)
        guard returnedAt == nil, (86_400...7 * 86_400).contains(elapsed) else { return false }
        returnedAt = now
        return true
    }
}
