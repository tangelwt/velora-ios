import Foundation
import ChatXCore
import ChatXIAP
import ChatXNetworking

public struct DrawImageQuotaPolicy: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let date: Date
        public let quality: ImageGenerateRequest.Quality

        public init(date: Date, quality: ImageGenerateRequest.Quality) {
            self.date = date
            self.quality = quality
        }
    }

    public var tier: Tier
    private var ledger: [Entry]

    public init(tier: Tier, ledger: [Entry] = []) {
        self.tier = tier
        self.ledger = ledger
    }

    public func monthlyLimit(for quality: ImageGenerateRequest.Quality) -> Int {
        let allowance = EntitlementPolicy(entitlements: Entitlements(tier: tier)).imageAllowance
        switch quality {
        case .standard:
            return allowance.standardMonthly
        case .hd:
            return allowance.premiumMonthly
        }
    }

    public func remaining(for quality: ImageGenerateRequest.Quality, now: Date = .now) -> Int {
        let calendar = Calendar.current
        let used = ledger.filter { entry in
            calendar.isDate(entry.date, equalTo: now, toGranularity: .month)
        }.count
        return max(0, monthlyLimit(for: quality) - used)
    }

    public func canGenerate(for quality: ImageGenerateRequest.Quality, now: Date = .now) -> Bool {
        remaining(for: quality, now: now) > 0
    }

    public func costAuthorization(
        for quality: ImageGenerateRequest.Quality,
        now: Date = .now
    ) -> VideoCostAuthorization {
        let bucket: String
        switch (quality, canGenerate(for: quality, now: now)) {
        case (.standard, true):
            bucket = "standard_image_monthly"
        case (.standard, false):
            bucket = "standard_image_coin"
        case (.hd, true):
            bucket = "premium_image_monthly"
        case (.hd, false):
            bucket = "premium_image_coin"
        }

        return VideoCostAuthorization(tier: tier.rawValue, creditBucket: bucket)
    }

    public mutating func recordGeneration(at date: Date, quality: ImageGenerateRequest.Quality) {
        ledger.append(Entry(date: date, quality: quality))
    }
}
