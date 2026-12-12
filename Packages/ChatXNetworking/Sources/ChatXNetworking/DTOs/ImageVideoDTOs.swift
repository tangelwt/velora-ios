import Foundation

public enum VeloraAIProvider: String, Codable, Sendable, Equatable {
    case google
}

public enum GoogleAIModel: String, Codable, Sendable, Equatable {
    case gemini31FlashLite = "gemini-3.1-flash-lite"
    case gemini3Flash = "gemini-3-flash-preview"
    // Nano Banana 2 (gemini-3.1-flash-image) and Nano Banana Pro (gemini-3-pro-image) currently
    // hang indefinitely against the live Gemini API on this project/key. Nano Banana 2 Lite is
    // the only image model confirmed working, so it's the sole Gemini image option for now.
    case nanoBanana2Lite = "gemini-3.1-flash-lite-image"
    case gemini25FlashTTS = "gemini-2.5-flash-preview-tts"
    case gemini31FlashTTS = "gemini-3.1-flash-tts-preview"
    case veo31Lite = "veo-3.1-lite"
    case veo31Fast = "veo-3.1-fast"
}

// MARK: Image

public struct ImageGenerateRequest: Codable, Sendable, Equatable {
    public let prompt: String
    public let style: String
    public let aspectRatio: AspectRatio
    public let quality: Quality
    public let nonce: UUID
    public let costAuthorization: VideoCostAuthorization?
    /// Identity anchor (owner 2026-07-17 face-lock): the companion's
    /// avatar rides along as a FLUX.2 reference image so every photo is
    /// the SAME person.
    public let inputImageB64: String?
    /// Batch 3 face-lock authorization: true whenever a reference image
    /// is sent — the server rejects any reference image without it. For
    /// a user-uploaded real photo it records the user's explicit
    /// affirmation they may use it (own photo or authorized; no
    /// celebrities, no minors); for the companion's own avatar the user
    /// likewise has the right to reuse it. Nil only for free generation
    /// with no reference image.
    public let faceLockAuthorized: Bool?
    /// Stable server asset ID (content hash) of the companion's own
    /// server-generated avatar, as returned in `reference_asset_id` by
    /// the generation/upload that produced it and saved on the profile.
    /// Lets the gateway confirm the synthetic source itself instead of
    /// treating "has a reference image" as user authorization. Falls
    /// back to the `/avatars/` filename segment derived from the avatar
    /// URL only when no saved ID exists. Nil for bundled/local
    /// references and for user-uploaded photos, which keep using
    /// `faceLockAuthorized`.
    public let referenceAssetID: String?

    public enum AspectRatio: String, Codable, Sendable, CaseIterable {
        case nineToSixteen = "9:16"
        case sixteenToNine = "16:9"
        case threeToFour = "3:4"
        case oneToOne = "1:1"
    }

    public enum Quality: String, Codable, Sendable, CaseIterable {
        case standard = "std"
        case hd       = "hd"
    }

    public var provider: VeloraAIProvider { .google }

    public var model: GoogleAIModel { .nanoBanana2Lite }

    enum CodingKeys: String, CodingKey {
        case prompt
        case style
        case aspectRatio = "aspect_ratio"
        case quality
        case nonce
        case costAuthorization = "cost_authorization"
        case inputImageB64 = "input_image"
        case faceLockAuthorized = "face_lock_authorized"
        case referenceAssetID = "reference_asset_id"
    }

    public init(
        prompt: String,
        style: String,
        aspectRatio: AspectRatio,
        quality: Quality,
        nonce: UUID = UUID(),
        costAuthorization: VideoCostAuthorization? = nil,
        inputImageB64: String? = nil,
        faceLockAuthorized: Bool? = nil,
        referenceAssetID: String? = nil
    ) {
        self.prompt = prompt
        self.style = style
        self.aspectRatio = aspectRatio
        self.quality = quality
        self.nonce = nonce
        self.costAuthorization = costAuthorization
        self.inputImageB64 = inputImageB64
        self.faceLockAuthorized = faceLockAuthorized
        self.referenceAssetID = referenceAssetID
    }
}

public struct ImageGenerateResponse: Codable, Sendable, Equatable {
    public let imageId: UUID
    public let url: URL
    public let watermarked: Bool
    public let costCents: Int
    /// Stable server asset ID of the generated image
    /// (`data.reference_asset_id`), when the gateway returns one.
    /// Callers generating a companion avatar save it on the profile.
    public let referenceAssetID: String?

    public init(imageId: UUID, url: URL, watermarked: Bool, costCents: Int, referenceAssetID: String? = nil) {
        self.imageId = imageId
        self.url = url
        self.watermarked = watermarked
        self.costCents = costCents
        self.referenceAssetID = referenceAssetID
    }
}

// MARK: Video

public struct VideoCostAuthorization: Codable, Sendable, Equatable {
    public let tier: String
    public let creditBucket: String
    public let clientCostAcknowledged: Bool

    enum CodingKeys: String, CodingKey {
        case tier
        case creditBucket = "credit_bucket"
        case clientCostAcknowledged = "client_cost_acknowledged"
    }

    public init(
        tier: String,
        creditBucket: String,
        clientCostAcknowledged: Bool = true
    ) {
        self.tier = tier
        self.creditBucket = creditBucket
        self.clientCostAcknowledged = clientCostAcknowledged
    }
}

public struct VideoSubmitRequest: Codable, Sendable, Equatable {
    public let prompt: String
    public let mode: Mode
    public let durationSeconds: Int     // 5 or 10
    public let quality: Quality
    public let referenceImageUrl: URL?
    public let aspectRatio: AspectRatio
    public let costAuthorization: VideoCostAuthorization?

    public enum Mode: String, Codable, Sendable, CaseIterable {
        case textToVideo  = "t2v"
        case imageToVideo = "i2v"
    }

    public enum Quality: String, Codable, Sendable, CaseIterable {
        case standard = "std"
        case pro      = "pro"
    }

    public enum AspectRatio: String, Codable, Sendable, CaseIterable {
        case sixteenToNine = "16:9"
        case nineToSixteen = "9:16"
        case oneToOne      = "1:1"
        case fourToThree   = "4:3"
    }

    public var provider: VeloraAIProvider { .google }

    public var model: GoogleAIModel {
        quality == .pro ? .veo31Fast : .veo31Lite
    }

    enum CodingKeys: String, CodingKey {
        case prompt
        case mode
        case durationSeconds = "duration_seconds"
        case quality
        case referenceImageUrl = "reference_image_url"
        case aspectRatio = "aspect_ratio"
        case costAuthorization = "cost_authorization"
    }

    public init(
        prompt: String,
        mode: Mode = .textToVideo,
        durationSeconds: Int = 5,
        quality: Quality = .standard,
        referenceImageUrl: URL? = nil,
        aspectRatio: AspectRatio = .sixteenToNine,
        costAuthorization: VideoCostAuthorization? = nil
    ) {
        self.prompt = prompt
        self.mode = mode
        self.durationSeconds = durationSeconds
        self.quality = quality
        self.referenceImageUrl = referenceImageUrl
        self.aspectRatio = aspectRatio
        self.costAuthorization = costAuthorization
    }
}

// MARK: TTS

public struct TTSSynthesizeRequest: Codable, Sendable, Equatable {
    public let text: String
    public let voice: String
    public let speed: Double
    public let provider: VeloraAIProvider
    public let model: GoogleAIModel
    public let format: String

    public init(
        text: String,
        voice: String,
        speed: Double,
        provider: VeloraAIProvider = .google,
        model: GoogleAIModel = .gemini25FlashTTS,
        format: String = "mp3"
    ) {
        self.text = text
        self.voice = voice
        self.speed = speed
        self.provider = provider
        self.model = model
        self.format = format
    }
}

public struct VideoStatus: Codable, Sendable, Equatable {
    public let jobId: String
    public let status: Status
    public let progressPct: Int
    public let resultURL: URL?
    /// Raw status string returned by the API (e.g. "submitted", "processing", "succeed")
    public let rawStatusText: String

    public enum Status: String, Codable, Sendable {
        case queued
        case processing
        case done
        case failed
    }

    public init(jobId: String, status: Status, progressPct: Int, resultURL: URL? = nil, rawStatusText: String = "") {
        self.jobId = jobId
        self.status = status
        self.progressPct = progressPct
        self.resultURL = resultURL
        self.rawStatusText = rawStatusText
    }
}
