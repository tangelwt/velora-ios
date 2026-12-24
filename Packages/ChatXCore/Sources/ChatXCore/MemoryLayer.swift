import Foundation

/// Prefix contract: docs/memory-layers.md. Do not add prefixes here without updating that file.
public enum MemoryLayer {
    public static let factPrefix = "[Fact] "
    public static let preferencePrefix = "[Preference] "
    public static let sharedEventPrefix = "[Shared event] "
    public static let storyPrefixes = ["[Shared signal] ", "[Shared choice] ", "[Shared date] "]
    public static let separator = " → "
    public static let deepestDefaultsKey = "velora.return.deepest"

    public enum Kind: String, Sendable {
        case fact, preference, sharedEvent, story
    }

    public struct Parsed: Equatable, Sendable {
        public let kind: Kind
        public let subject: String
        public let text: String
        public let stored: String
    }

    public struct Extracted: Equatable, Sendable {
        public let kind: Kind
        public let subject: String
        public let text: String
    }

    public struct WritePlan: Equatable, Sendable {
        public enum Action: String, Sendable { case skip, insert, update }
        public let action: Action
        public let id: UUID?
        public let text: String
    }

    public static func normalize(_ text: String) -> String {
        let collapsed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if collapsed.hasPrefix("用户") { return String(collapsed.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        if collapsed.hasPrefix("user ") { return String(collapsed.dropFirst(5)) }
        return collapsed
    }

    public static func parse(_ text: String) -> Parsed? {
        if storyPrefixes.contains(where: { text.hasPrefix($0) }) {
            return Parsed(kind: .story, subject: "", text: text, stored: text)
        }
        if text.hasPrefix(preferencePrefix) {
            let value = String(text.dropFirst(preferencePrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : Parsed(kind: .preference, subject: "", text: value, stored: text)
        }
        if text.hasPrefix(sharedEventPrefix) {
            let rest = String(text.dropFirst(sharedEventPrefix.count))
            guard let split = rest.range(of: separator) else { return nil }
            let subject = String(rest[..<split.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(rest[split.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard subject == "open" || subject == "done", !value.isEmpty else { return nil }
            return Parsed(kind: .sharedEvent, subject: subject, text: value, stored: text)
        }
        if text.hasPrefix(factPrefix) {
            let value = String(text.dropFirst(factPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : Parsed(kind: .fact, subject: "", text: value, stored: text)
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : Parsed(kind: .fact, subject: "", text: value, stored: text)
    }

    public static func encode(kind: Kind, subject: String = "", text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        if kind == .preference { return preferencePrefix + value }
        if kind == .sharedEvent {
            let mark = subject == "done" ? "done" : "open"
            return sharedEventPrefix + mark + separator + value
        }
        let reserved = [factPrefix, preferencePrefix, sharedEventPrefix] + storyPrefixes
        return reserved.contains(where: { value.hasPrefix($0) }) ? factPrefix + value : value
    }

    public static func looksLikeSharedEvent(_ text: String) -> Bool {
        let pattern = "上次|还没|未完成|答应|约定|做到哪|last time|unfinished|promised|we left|where we"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static func classify(layer: String?, subject: String?, text: String) -> Extracted? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        var kind: Kind = layer == "preference" ? .preference : layer == "shared_event" ? .sharedEvent : .fact
        var mark = subject == "done" ? "done" : "open"
        if kind != .sharedEvent && looksLikeSharedEvent(value) {
            kind = .sharedEvent
            mark = "open"
        }
        if kind != .sharedEvent { mark = "" }
        return Extracted(kind: kind, subject: mark, text: value)
    }

    public static func inScope(companionID: String, deepestID: String?) -> Bool {
        if FlagshipRole(catalogID: companionID) != nil { return true }
        guard let deepestID, !deepestID.isEmpty else { return false }
        return companionID == deepestID
    }

    public static func select(_ items: [MemoryItem]) -> [MemoryItem] {
        var facts: [MemoryItem] = []
        var preferences: [MemoryItem] = []
        var events: [(MemoryItem, Parsed)] = []
        for item in items {
            guard let parsed = parse(item.text), parsed.kind != .story else { continue }
            switch parsed.kind {
            case .preference: preferences.append(item)
            case .sharedEvent: events.append((item, parsed))
            case .fact: facts.append(item)
            case .story: break
            }
        }
        facts.sort {
            if ($0.source == .user) != ($1.source == .user) { return $0.source == .user }
            return $0.createdAt < $1.createdAt
        }
        preferences.sort {
            if ($0.source == .user) != ($1.source == .user) { return $0.source == .user }
            return $0.updatedAt > $1.updatedAt
        }
        let open = events.filter { $0.1.subject == "open" }.max { $0.0.updatedAt < $1.0.updatedAt }?.0
        let done = events.filter { $0.1.subject == "done" }.max { $0.0.updatedAt < $1.0.updatedAt }?.0
        return Array(facts.prefix(8)) + Array(preferences.prefix(8)) + [open, done].compactMap { $0 }
    }

    public static func planWrite(existing: [MemoryItem], extracted: Extracted, forgotten: [String]) -> WritePlan {
        let key = normalize(extracted.text)
        if forgotten.map(normalize).contains(key) {
            return WritePlan(action: .skip, id: nil, text: "")
        }
        let rows = existing.compactMap { item -> (MemoryItem, Parsed)? in
            guard let parsed = parse(item.text), parsed.kind == extracted.kind else { return nil }
            return (item, parsed)
        }
        let match: (MemoryItem, Parsed)?
        if extracted.kind == .sharedEvent && extracted.subject == "open" {
            match = rows.first { $0.1.subject == "open" }
        } else {
            match = rows.first {
                let current = normalize($0.1.text)
                return current == key || current.contains(key) || key.contains(current)
            }
        }
        let encoded = encode(kind: extracted.kind, subject: extracted.subject, text: extracted.text)
        guard let match else { return WritePlan(action: .insert, id: nil, text: encoded) }
        if match.0.source == .user || match.0.text == encoded {
            return WritePlan(action: .skip, id: match.0.id, text: encoded)
        }
        return WritePlan(action: .update, id: match.0.id, text: encoded)
    }

    public static func forgottenTexts(namespace: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: namespace + ".forgottenText") ?? []
    }

    public static func rememberForgotten(text: String, namespace: String) {
        let key = namespace + ".forgottenText"
        var values = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        values.insert(normalize(parse(text)?.text ?? text))
        UserDefaults.standard.set(values.sorted(), forKey: key)
    }

    public static func clearForgotten(text: String, namespace: String) {
        let key = namespace + ".forgottenText"
        let target = normalize(parse(text)?.text ?? text)
        let values = (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { normalize($0) != target }
        UserDefaults.standard.set(values, forKey: key)
    }
}
