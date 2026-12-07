import Foundation

/// App-wide theme choice, persisted via @AppStorage("chatx.theme").
/// Extracted from the retired ChatX-era SettingsView (deleted 2026-07-23
/// pre-launch cleanup) — the enum is load-bearing, the old picker UI wasn't.
enum ThemePref: String, CaseIterable, Codable {
    case warmPurple, pureWhite

    /// Legacy raw values that may be stored in UserDefaults — map them to nearest valid case.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "warmPurple": self = .warmPurple
        case "pureWhite":  self = .pureWhite
        default:           self = .pureWhite  // pureBlack / coolBlue → white
        }
    }
}
