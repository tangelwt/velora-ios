import Foundation
import SwiftData

@Model
public final class ImageGenerationRecord {

    @Attribute(.unique) public var id: UUID
    /// Which companion this image was generated for — nil for generic (non-companion)
    /// generations like the Draw tab. Lets us build a per-companion photo pool.
    public var companionId: String?
    public var prompt: String
    public var style: String
    public var aspectRatio: String      // "1:1" | "9:16" | "16:9" | "3:4"
    public var quality: String          // "std" | "hd"
    public var remoteURL: String
    public var localCachePath: String?
    public var createdAt: Date
    public var watermarked: Bool

    public init(
        id: UUID = UUID(),
        companionId: String? = nil,
        prompt: String,
        style: String,
        aspectRatio: String,
        quality: String,
        remoteURL: String,
        localCachePath: String? = nil,
        createdAt: Date = .now,
        watermarked: Bool = false
    ) {
        self.id = id
        self.companionId = companionId
        self.prompt = prompt
        self.style = style
        self.aspectRatio = aspectRatio
        self.quality = quality
        self.remoteURL = remoteURL
        self.localCachePath = localCachePath
        self.createdAt = createdAt
        self.watermarked = watermarked
    }
}

@Model
public final class VideoGenerationRecord {

    @Attribute(.unique) public var id: UUID
    public var jobId: String
    public var prompt: String
    public var mode: String             // "t2v" | "i2v"
    public var duration: Int            // 5 | 10
    public var quality: String          // "std" | "pro"
    public var status: String           // "queued" | "processing" | "done" | "failed"
    public var progressPct: Int
    public var remoteURL: String?
    public var localCachePath: String?
    public var createdAt: Date
    public var completedAt: Date?
    public var pendingCoinCost: Int?
    public var coinsDebitedAt: Date?

    public init(
        id: UUID = UUID(),
        jobId: String,
        prompt: String,
        mode: String,
        duration: Int,
        quality: String,
        status: String = "queued",
        progressPct: Int = 0,
        remoteURL: String? = nil,
        localCachePath: String? = nil,
        createdAt: Date = .now,
        completedAt: Date? = nil,
        pendingCoinCost: Int? = nil,
        coinsDebitedAt: Date? = nil
    ) {
        self.id = id
        self.jobId = jobId
        self.prompt = prompt
        self.mode = mode
        self.duration = duration
        self.quality = quality
        self.status = status
        self.progressPct = progressPct
        self.remoteURL = remoteURL
        self.localCachePath = localCachePath
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.pendingCoinCost = pendingCoinCost
        self.coinsDebitedAt = coinsDebitedAt
    }
}
