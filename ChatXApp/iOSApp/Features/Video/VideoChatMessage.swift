import Foundation

/// One entry in the video chat conversation (the secondary page).
struct VideoChatMessage: Identifiable, Equatable {
    let id: UUID
    let role: Role
    var text: String
    var progressPct: Int
    var seed: UInt32

    enum Role: Sendable, Equatable {
        case user
        case generating
        case video
    }

    init(
        id: UUID = UUID(),
        role: Role,
        text: String = "",
        progressPct: Int = 0,
        seed: UInt32 = UInt32.random(in: 0...UInt32.max)
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.progressPct = progressPct
        self.seed = seed
    }
}
