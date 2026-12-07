import Foundation
import SwiftData

@Model
public final class GuestSession {

    @Attribute(.unique) public var deviceId: String   // hashed identifierForVendor
    public var messagesUsed: Int
    public var startedAt: Date

    public init(deviceId: String, messagesUsed: Int = 0, startedAt: Date = .now) {
        self.deviceId = deviceId
        self.messagesUsed = messagesUsed
        self.startedAt = startedAt
    }
}
