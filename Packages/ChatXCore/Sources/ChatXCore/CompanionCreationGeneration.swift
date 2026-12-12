import Foundation

public struct CompanionCreationParameters: Codable, Equatable, Sendable {
    public let archetype: String
    public let visualStyle: String
    public let identity: String
    public let heritage: String
    public let ageRange: String
    public let age: Int
    /// Empty for characters created before this step existed — callers must
    /// tolerate it rather than emit a dangling "Body type: ." fragment.
    public let bodyType: String
    public let vibe: String
    public let dynamic: String
    public let spiceLevel: String
    public let voice: String
    public let role: String
    public let fantasyOrigin: String
    public let visibility: String

    public init(
        archetype: String,
        visualStyle: String,
        identity: String,
        heritage: String = "",
        ageRange: String,
        age: Int,
        bodyType: String = "",
        vibe: String,
        dynamic: String,
        spiceLevel: String,
        voice: String,
        role: String,
        fantasyOrigin: String,
        visibility: String
    ) {
        self.archetype = archetype
        self.visualStyle = visualStyle
        self.identity = identity
        self.heritage = heritage
        self.ageRange = ageRange
        self.age = age
        self.bodyType = bodyType
        self.vibe = vibe
        self.dynamic = dynamic
        self.spiceLevel = spiceLevel
        self.voice = voice
        self.role = role
        self.fantasyOrigin = fantasyOrigin
        self.visibility = visibility
    }

    /// True when the character has a fantasy species. The no-fantasy option is
    /// stored as "Human" (renamed from "None" 2026-07-18); both spellings mean
    /// a plain human setting so older saved drafts keep working.
    public var hasFantasyOrigin: Bool {
        fantasyOrigin != "None" && fantasyOrigin != "Human"
    }
}

public struct CompanionAvatarCandidate: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let urlString: String
    public let prompt: String
    public let negativePrompt: String
    /// Stable server asset ID (`reference_asset_id`) of the generated
    /// avatar, saved onto the profile at creation so later reference
    /// generation cites the registered synthetic source. Nil for mock
    /// candidates and older gateways that don't return it.
    public let referenceAssetID: String?

    public init(id: String, urlString: String, prompt: String, negativePrompt: String, referenceAssetID: String? = nil) {
        self.id = id
        self.urlString = urlString
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.referenceAssetID = referenceAssetID
    }
}

public enum CompanionGenerationError: Error, Equatable, Sendable {
    case noResults
    case networkTimeout
    case contentRejected
}

public enum CharacterPromptBuilder {
    public static func avatarPrompt(for parameters: CompanionCreationParameters) -> String {
        let origin = parameters.hasFantasyOrigin
            ? ", \(parameters.fantasyOrigin) fantasy elements"
            : ""
        // Always state the adult age plainly; no "youthful" framing
        // (batch 3 age-ambiguity tightening).
        let ageDesc = "a \(parameters.age)-year-old adult"
        return [
            "\(parameters.visualStyle) portrait of \(ageDesc)\(parameters.heritage.isEmpty ? "" : " \(parameters.heritage)") \(parameters.identity)",
            bodyPhrase(for: parameters),
            "\(parameters.archetype) personality",
            "\(parameters.role) styling",
            "attractive, good-looking, well-groomed",
            lightingPhrase(for: parameters),
            "high detail\(origin)"
        ]
        .filter { !$0.isEmpty }   // pre-bodyType characters would leave ", ,"
        .joined(separator: ", ")
    }

    /// Maps the picked build onto wording an image model actually acts on.
    /// The UI labels alone ("Pear", "Curvy") are too terse to steer a
    /// generator; these spell out the silhouette instead. Empty for characters
    /// made before this step existed, so nothing dangles in the prompt.
    private static func bodyPhrase(for parameters: CompanionCreationParameters) -> String {
        switch parameters.bodyType {
        case "Petite":      return "petite, small delicate frame"
        case "Slim":        return "slim, slender build"
        case "Athletic":    return "athletic, toned physique"
        case "Curvy":       return "curvy figure with a defined waist"
        case "Pear":        return "pear-shaped, fuller hips and a narrow waist"
        case "Hourglass":   return "hourglass figure, balanced with a cinched waist"
        case "Full-figured":return "full-figured, softly voluptuous build"
        case "Tall & Lean": return "tall and long-limbed, willowy build"
        case "":            return ""
        default:            return "\(parameters.bodyType) build"
        }
    }

    private static func lightingPhrase(for parameters: CompanionCreationParameters) -> String {
        switch parameters.visualStyle {
        case "Anime", "2D Illustration":
            return "clean anime-style lighting, vivid colors"
        case "3D Stylized":
            return "bright 3D render lighting, vibrant palette"
        default:
            // HARD ban (owner second ruling 2026-07-19): the softened
            // "default unless asked" wording let the sepia drift come back.
            return "bright neutral daylight, accurate clean white balance, vibrant true-to-life colors, absolutely no sepia, no yellow tint, no vintage filter"
        }
    }

    public static func avatarNegativePrompt(for parameters: CompanionCreationParameters) -> String {
        var terms = [
            "minor",
            "underage",
            "childlike",
            "explicit nudity",
            "pornographic content",
            "graphic sexual content",
            "violence",
            "distorted face",
            "extra fingers",
            "low quality"
        ]
        if parameters.spiceLevel == "Sweet" || parameters.spiceLevel == "Flirty" {
            terms.append(contentsOf: [
                "fully clothed",
                "tasteful",
                "no explicit content"
            ])
        } else {
            terms.append("no explicit content")
        }
        return terms.joined(separator: ", ")
    }

    public static func namePrompt(for parameters: CompanionCreationParameters) -> String {
        let originDescriptor = parameters.hasFantasyOrigin ? "\(parameters.fantasyOrigin) " : ""
        return """
        Suggest 3 names for a \(originDescriptor)\(parameters.heritage.isEmpty ? "" : "\(parameters.heritage) ")\(parameters.identity) character with a \(parameters.archetype) personality archetype. Names should feel \(nameTone(for: parameters)) and fit a \(parameters.role) profession. First name only, no surname or last name. Return only names, no explanation.
        """
    }

    private static func nameTone(for parameters: CompanionCreationParameters) -> String {
        if parameters.archetype.localizedCaseInsensitiveContains("Femme Fatale")
            || parameters.archetype.localizedCaseInsensitiveContains("Elegant") {
            return "elegant and mysterious"
        }
        if parameters.archetype.localizedCaseInsensitiveContains("Girl Next Door") {
            return "warm and familiar"
        }
        if parameters.hasFantasyOrigin {
            return "mythic and memorable"
        }
        return "distinct and emotionally resonant"
    }
}

public protocol NameSuggestionService: Sendable {
    func suggestNames(for parameters: CompanionCreationParameters) async throws -> [String]
}

public protocol AvatarGenerationService: Sendable {
    /// `referenceImageB64` — when the user uploaded their own photo, it rides
    /// along as a face-lock reference: generation keeps that face. nil means
    /// free generation (owner's three rules 2026-07-18: no image → free,
    /// system image → free, uploaded image → face-locked).
    /// `faceLockAuthorized` must be true when `referenceImageB64` is a
    /// user-uploaded real photo: the user has affirmed it is their own
    /// photo or one they are authorized to use (no celebrities, no
    /// minors). Callers must not pass a reference without it.
    func generateAvatars(
        for parameters: CompanionCreationParameters,
        regenerateCount: Int,
        referenceImageB64: String?,
        faceLockAuthorized: Bool
    ) async throws -> [CompanionAvatarCandidate]
}

public extension AvatarGenerationService {
    func generateAvatars(
        for parameters: CompanionCreationParameters,
        regenerateCount: Int
    ) async throws -> [CompanionAvatarCandidate] {
        try await generateAvatars(
            for: parameters,
            regenerateCount: regenerateCount,
            referenceImageB64: nil,
            faceLockAuthorized: false
        )
    }
}

public struct MockNameSuggestionService: NameSuggestionService {
    public init() {}

    public func suggestNames(for parameters: CompanionCreationParameters) async throws -> [String] {
        try await Task.sleep(nanoseconds: 350_000_000)
        if parameters.archetype.localizedCaseInsensitiveContains("Femme Fatale")
            || parameters.archetype.localizedCaseInsensitiveContains("Elegant Stranger") {
            // "Seraphine" removed (owner 2026-07-28): it is a League of
            // Legends champion name and BFL's moderation refuses any prompt
            // containing it, so a character named that could never get a photo.
            return ["Séverine", "Isolde", "Vesper"]
        }
        if parameters.archetype.localizedCaseInsensitiveContains("Ice Queen") {
            return ["Celeste", "Eira", "Noelle"]
        }
        if parameters.identity == "Male" {
            return ["Dorian", "Lucien", "Cassian"]
        }
        if parameters.hasFantasyOrigin {
            return ["Nyx", "Aurelia", "Selene"]
        }
        return ["Mira", "Lena", "Aria"]
    }
}

public struct MockAvatarGenerationService: AvatarGenerationService {
    public init() {}

    public func generateAvatars(
        for parameters: CompanionCreationParameters,
        regenerateCount: Int,
        referenceImageB64: String?,
        faceLockAuthorized: Bool
    ) async throws -> [CompanionAvatarCandidate] {
        try await Task.sleep(nanoseconds: 650_000_000)
        let prompt = CharacterPromptBuilder.avatarPrompt(for: parameters)
        let negativePrompt = CharacterPromptBuilder.avatarNegativePrompt(for: parameters)
        let seedBase = [
            parameters.visualStyle,
            parameters.identity,
            parameters.archetype,
            parameters.vibe,
            parameters.role,
            parameters.fantasyOrigin,
            "\(regenerateCount)"
        ].joined(separator: "-")
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "&", with: "and")
        return (0..<1).map { index in
            let id = "\(seedBase)-\(index)"
            return CompanionAvatarCandidate(
                id: id,
                urlString: "mock://velora/avatar/\(id)?regen=\(regenerateCount)&variant=\(index)",
                prompt: prompt,
                negativePrompt: negativePrompt
            )
        }
    }
}
