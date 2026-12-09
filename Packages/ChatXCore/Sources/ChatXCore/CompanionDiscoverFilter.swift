import Foundation

public struct CompanionDiscoverFilter: Sendable, Equatable {
    public enum Category: String, CaseIterable, Sendable {
        case all = "All"
        case new = "New"
        case idol = "Idol"
        case femmeFatale = "Femme Fatale"
        case girlNextDoor = "Girl Next Door"
        case iceQueen = "Ice Queen"
        case boss = "Boss / CEO"
        case fantasy = "Fantasy"
        case goth = "Goth"
        case boyfriend = "Boyfriend"
    }

    public enum VisualStyle: String, CaseIterable, Sendable {
        case photoreal = "Photoreal"
        case anime = "Anime"
        case cinematic3D = "3D Cinematic"
        case comic = "Comic"
        case fantasy = "Fantasy"

        fileprivate init?(storedValue: String) {
            switch storedValue {
            case "photoreal", "realistic": self = .photoreal
            case "anime", "manga": self = .anime
            case "3d cinematic": self = .cinematic3D
            case "comic", "cartoon": self = .comic
            case "fantasy": self = .fantasy
            default: return nil
            }
        }
    }

    public enum AgeRange: String, CaseIterable, Sendable {
        case ages18To21 = "18–21"
        case ages22To27 = "22–27"
        case ages28To35 = "28–35"
        case ages36To44 = "36–44"
        case ages45Plus = "45+"

        fileprivate func contains(_ age: Int) -> Bool {
            switch self {
            case .ages18To21: (18...21).contains(age)
            case .ages22To27: (22...27).contains(age)
            case .ages28To35: (28...35).contains(age)
            case .ages36To44: (36...44).contains(age)
            case .ages45Plus: age >= 45
            }
        }
    }

    public var category: Category
    public var visualStyle: VisualStyle?
    public var ageRange: AgeRange?

    public init(category: Category = .all, visualStyle: VisualStyle? = nil, ageRange: AgeRange? = nil) {
        self.category = category
        self.visualStyle = visualStyle
        self.ageRange = ageRange
    }

    public var isActive: Bool {
        category != .all || visualStyle != nil || ageRange != nil
    }

    public func matches(_ profile: CompanionProfile, isNew: Bool = false, publishedPrompt: String? = nil) -> Bool {
        if let ageRange, !ageRange.contains(profile.age) { return false }
        if category == .new && !isNew { return false }
        guard visualStyle != nil || (category != .all && category != .new) else { return true }

        var choices = Self.creationChoices(in: profile.systemPromptProfile)
        if choices.isEmpty, let publishedPrompt {
            choices = Self.creationChoices(in: publishedPrompt)
        }
        let tags = Set(profile.personalityTags.map(Self.normalized))
        if let visualStyle, Self.visualStyle(of: profile, choices: choices, tags: tags) != visualStyle { return false }

        // The chosen archetype is authoritative. Older profiles and bundled
        // characters can still use their explicitly attached tags.
        let archetypes = choices["archetype"].map { Set([$0]) } ?? tags
        switch category {
        case .all, .new:
            return true
        case .idol:
            return !archetypes.isDisjoint(with: ["idol", "k-pop idol", "k-pop", "kpop"])
        case .femmeFatale:
            return archetypes.contains("femme fatale")
        case .girlNextDoor:
            return archetypes.contains("girl next door") && Self.identity(of: profile, choices: choices) == "female"
        case .iceQueen:
            return archetypes.contains("ice queen")
        case .boss:
            return choices["role"] == "ceo"
                || !archetypes.isDisjoint(with: ["boss / ceo", "ceo", "dominant boss"])
        case .fantasy:
            let origins: Set<String> = ["fantasy", "vampire", "elf", "witch", "android", "android body", "digital ai", "space royalty", "myth"]
            if let origin = choices["fantasy origin"], origins.contains(origin) { return true }
            return !archetypes.isDisjoint(with: origins)
        case .goth:
            return !archetypes.isDisjoint(with: ["goth", "gothic"])
        case .boyfriend:
            guard Self.identity(of: profile, choices: choices) == "male" else { return false }
            let relationship = Self.normalized(profile.relationshipStyle)
            return relationship == "boyfriend experience" || relationship == "boyfriend"
                || !archetypes.isDisjoint(with: ["boyfriend", "boyfriend experience", "golden retriever boyfriend"])
        }
    }

    private static func identity(of profile: CompanionProfile, choices: [String: String]) -> String? {
        if let identity = choices["gender and identity"] { return identity }
        guard profile.isOfficial else { return nil }
        switch profile.id {
        case "chloe": return "female"
        case "felix": return "male"
        default: return nil
        }
    }

    private static func visualStyle(of profile: CompanionProfile, choices: [String: String], tags: Set<String>) -> VisualStyle? {
        if let storedValue = choices["visual style"] { return VisualStyle(storedValue: storedValue) }
        let styles = Set(tags.compactMap { VisualStyle(storedValue: $0) }.filter { $0 != .fantasy })
        if styles.count == 1 { return styles.first }
        return styles.isEmpty && profile.isOfficial ? .photoreal : nil
    }

    private static func creationChoices(in prompt: String) -> [String: String] {
        guard let metadata = CompanionProfile.savedCreationVisualDirection(in: prompt) else { return [:] }
        var result: [String: String] = [:]
        for part in metadata.components(separatedBy: ". ") {
            let field = part.split(separator: ":", maxSplits: 1).map { normalized(String($0)) }
            guard field.count == 2 else { continue }
            switch field[0] {
            case "archetype", "gender and identity", "visual style", "role", "fantasy origin":
                guard result[field[0]] == nil else { return [:] }
                result[field[0]] = field[1]
            default:
                continue
            }
        }
        return result
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
