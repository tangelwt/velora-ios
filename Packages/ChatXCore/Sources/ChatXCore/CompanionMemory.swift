import Foundation

/// Portable typed memories for the existing v1 text field. The stable record
/// ID belongs to MemoryItem. Old clients can still read this representation.
public struct CompanionMemory: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case fact = "Fact"
        case signal = "Shared signal"
        case choice = "Shared choice"
        case date = "Shared date"

        fileprivate var prefix: String { "[\(rawValue)] " }
    }

    public let kind: Kind
    public let subject: String
    public let value: String
    private static let separator = " → "

    public init?(kind: Kind, subject: String = "", value: String) {
        let title = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return nil }
        if kind != .fact {
            guard !title.isEmpty, !title.contains(Self.separator),
                  !title.contains(where: \.isNewline) else { return nil }
        }
        if kind == .date {
            guard content.utf8.count == 10, let day = try? Date.ISO8601FormatStyle().year().month().day().parse(content),
                  day.formatted(Date.ISO8601FormatStyle().year().month().day()) == content else { return nil }
        }
        self.kind = kind
        self.subject = kind == .fact ? "" : title
        self.value = content
    }

    public var storedText: String {
        if kind == .fact {
            return Kind.allCases.contains { value.hasPrefix($0.prefix) } ? kind.prefix + value : value
        }
        return kind.prefix + subject + Self.separator + value
    }

    public init(storedText text: String) {
        if let kind = Kind.allCases.first(where: { text.hasPrefix($0.prefix) }), kind != .fact {
            let rest = String(text.dropFirst(kind.prefix.count))
            if let split = rest.range(of: Self.separator),
               let parsed = Self(kind: kind, subject: String(rest[..<split.lowerBound]),
                                 value: String(rest[split.upperBound...])), parsed.storedText == text {
                self = parsed
                return
            }
        }
        kind = .fact
        subject = ""
        let unescaped = String(text.dropFirst(Kind.fact.prefix.count))
        value = text.hasPrefix(Kind.fact.prefix) && Kind.allCases.contains { unescaped.hasPrefix($0.prefix) }
            ? unescaped : text
    }
}
