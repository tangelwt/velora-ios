import Foundation

/// The user-facing label for the underlying LLM tier (Requirements 3.9, 3.10).
///
/// In the CN region, only the abstract labels `fast` / `smart` / `deep` are surfaced —
/// provider model names are hidden (Requirement 9.3). In the Global region, the brand
/// names are surfaced directly (`gpt4oMini`, `gpt4o`, `claudeSonnet4`, `gemini25Pro`).
///
/// The App always sends the raw label to the Gateway; the Gateway performs the
/// **Model Tier Mapping** (Glossary) to a concrete provider model.
public enum ModelTierLabel: String, Sendable, Codable, Hashable, CaseIterable {
    // CN abstract tiers (Requirement 3.9.1)
    case fast    // → DeepSeek-Chat
    case smart   // → DeepSeek-V3
    case deep    // → DeepSeek-R1

    // Global concrete brands (Requirement 3.10.2)
    case gpt4oMini      = "gpt-4o-mini"
    case gpt4o          = "gpt-4o"
    case claudeSonnet4  = "claude-sonnet-4"
    case gemini25Pro    = "gemini-2.5-pro"

    /// The tier required to use this model (Requirements 3.9.2-4, 3.10.3-5).
    public var requiredTier: Tier {
        switch self {
        case .fast, .gpt4oMini:                return .free
        case .smart, .gpt4o:                   return .pro
        case .deep, .claudeSonnet4, .gemini25Pro: return .pro
        }
    }

    /// The set of labels valid for the active region.
    public static func availableLabels(for region: Region) -> [ModelTierLabel] {
        switch region {
        case .cn:     return [.fast, .smart, .deep]
        case .global: return [.gpt4oMini, .gpt4o, .claudeSonnet4, .gemini25Pro]
        }
    }

    /// User-facing display string (Requirements 3.9.1 / 3.10.2).
    public var displayLabel: String {
        switch self {
        case .fast:           return "快速"
        case .smart:          return "智能"
        case .deep:           return "深度"
        case .gpt4oMini:      return "GPT-4o mini"
        case .gpt4o:          return "GPT-4o"
        case .claudeSonnet4:  return "Claude Sonnet 4"
        case .gemini25Pro:    return "Gemini 2.5 Pro"
        }
    }
}
