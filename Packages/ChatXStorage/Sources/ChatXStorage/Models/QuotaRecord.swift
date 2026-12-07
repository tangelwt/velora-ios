import Foundation
import SwiftData

/// Local mirror of server-authoritative quota state (Design §5.1).
@Model
public final class QuotaRecord {

    @Attribute(.unique) public var compositeKey: String   // "<userId>:<bucket>:<period>"
    public var bucket: String                              // "chat" | "image_std" | …
    public var period: String                              // "2025-09-30" or "2025-09"
    public var used: Int
    public var limit: Int
    public var refreshedAt: Date

    public init(compositeKey: String, bucket: String, period: String,
                used: Int, limit: Int, refreshedAt: Date = .now) {
        self.compositeKey = compositeKey
        self.bucket = bucket
        self.period = period
        self.used = used
        self.limit = limit
        self.refreshedAt = refreshedAt
    }
}

@Model
public final class ConsumablePackBalance {

    @Attribute(.unique) public var compositeKey: String   // "<userId>:<bucket>"
    public var bucket: String                              // "image_std" | …
    public var balance: Int
    public var updatedAt: Date

    public init(compositeKey: String, bucket: String, balance: Int, updatedAt: Date = .now) {
        self.compositeKey = compositeKey
        self.bucket = bucket
        self.balance = balance
        self.updatedAt = updatedAt
    }
}
