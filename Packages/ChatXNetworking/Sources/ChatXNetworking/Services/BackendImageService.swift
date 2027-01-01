import Foundation
import ChatXCore

/// ImageService implementation that sends image generation requests to the Velora Gateway.
/// Backend 负责 Google/Gemini API 鉴权，App 端不持有 provider key。
public final class BackendImageService: ImageService, @unchecked Sendable {

    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = GatewayBaseURL.current) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 150
        self.session = URLSession(configuration: config)
    }

    public func generate(_ request: ImageGenerateRequest) async throws -> ImageGenerateResponse {
        try await generate(request, account: BackendAuth.sessionUserID, canRefreshSession: true)
    }

    private func generate(_ request: ImageGenerateRequest, account: String?, canRefreshSession: Bool) async throws -> ImageGenerateResponse {
        let styledPrompt: String
        if request.style.isEmpty || request.prompt.contains(request.style) {
            styledPrompt = request.prompt
        } else {
            styledPrompt = "\(request.prompt)，\(request.style)风格"
        }

        var body = Self.requestBody(for: request, styledPrompt: styledPrompt)
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let url = baseURL.appendingPathComponent("v1/image/generate")
        // Balance/tier can change after a lost response. The media input
        // itself identifies the pending attempt, not the predicted price.
        body.removeValue(forKey: "cost_authorization")
        let input = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let retry = account.map { MediaRetryToken(account: $0, feature: .image, endpoint: url, input: input) }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = bodyData
        urlRequest.setValue(retry?.id, forHTTPHeaderField: "Idempotency-Key")
        BackendAuth.attach(to: &urlRequest)
        guard account == BackendAuth.sessionUserID else { throw CancellationError() }

        let (data, response) = try await session.data(for: urlRequest)
        if let httpResponse = response as? HTTPURLResponse,
           httpResponse.statusCode == 401,
           canRefreshSession {
            let result = try await BackendSession.shared.refresh(baseURL: baseURL, session: session)
            // Energy generation is account-only; signed out this is a
            // sign-in prompt upstream, never a guest generation.
            if case .guestLocal = result { throw ImageError.insufficientEnergy }
            return try await generate(request, account: account, canRefreshSession: false)
        }
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            if let http = response as? HTTPURLResponse, [400, 402, 410, 422].contains(http.statusCode) {
                retry?.finish()
            }
            throw Self.responseError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        }
        let result = try JSONDecoder().decode(BackendImageResponse.self, from: data)
        guard result.code == 10000,
              let urlStr = result.data?.firstImageURL,
              let imageURL = URL(string: urlStr) else {
            throw ImageError.generationFailed(result.message ?? "未知错误")
        }
        retry?.finish()
        guard account == BackendAuth.sessionUserID else { throw CancellationError() }
        return ImageGenerateResponse(
            imageId: UUID(),
            url: imageURL,
            watermarked: false,
            costCents: 0,
            referenceAssetID: result.data?.reference_asset_id
        )
    }

    static func responseError(statusCode: Int, data: Data) -> ImageError {
        if statusCode == 402, (try? JSONDecoder().decode(BackendImageResponse.self, from: data))?.code == 40230 {
            return .insufficientEnergy
        }
        return .httpError(statusCode)
    }

    /// Manual JSON body for `POST /v1/image/generate`. Every DTO field
    /// that belongs on the wire must be copied here explicitly — the
    /// face-lock authorization flag was once added to the DTO but never
    /// sent from this dictionary, so every reference-image generation
    /// (chat photo, unlock photo, avatar regenerate) was rejected 403.
    /// `nonce` is a local request identity only and stays off the wire.
    static func requestBody(for request: ImageGenerateRequest, styledPrompt: String) -> [String: Any] {
        let (w, h) = sizeFor(request.aspectRatio, quality: request.quality)
        var reqBody: [String: Any] = [
            "provider": request.provider.rawValue,
            "model": request.model.rawValue,
            "prompt": styledPrompt,
            "style": request.style,
            "aspect_ratio": request.aspectRatio.rawValue,
            "quality": request.quality.rawValue,
            "width": w,
            "height": h,
            "output_count": 1
        ]
        if let referenceB64 = request.inputImageB64 {
            reqBody["input_image"] = referenceB64
        }
        if let faceLockAuthorized = request.faceLockAuthorized {
            reqBody["face_lock_authorized"] = faceLockAuthorized
        }
        if let referenceAssetID = request.referenceAssetID, !referenceAssetID.isEmpty {
            reqBody["reference_asset_id"] = referenceAssetID
        }
        let costAuthorization = request.costAuthorization ?? defaultCostAuthorization(for: request.quality)
        reqBody["cost_authorization"] = [
            "tier": costAuthorization.tier,
            "credit_bucket": costAuthorization.creditBucket,
            "client_cost_acknowledged": costAuthorization.clientCostAcknowledged
        ]
        return reqBody
    }

    // MARK: - 尺寸映射（标准 2K / 超清 4K）

    /// BFL enforces a hard 4MP cap (width*height <= 2048*2048) — the old
    /// "4K" sizes (~16.8MP) were rejected outright, and megapixel-based
    /// billing makes oversized requests expensive anyway. Standard targets
    /// ~1MP (plenty for a phone screen); HD targets the 4MP ceiling.
    private static func sizeFor(_ ratio: ImageGenerateRequest.AspectRatio, quality: ImageGenerateRequest.Quality) -> (Int, Int) {
        let isHD = quality == .hd
        switch ratio {
        case .oneToOne:
            return isHD ? (2048, 2048) : (1024, 1024)
        case .nineToSixteen:
            return isHD ? (1440, 2560) : (736, 1312)
        case .sixteenToNine:
            return isHD ? (2560, 1440) : (1312, 736)
        case .threeToFour:
            return isHD ? (1728, 2304) : (896, 1184)
        }
    }

    private static func defaultCostAuthorization(for quality: ImageGenerateRequest.Quality) -> VideoCostAuthorization {
        switch quality {
        case .standard:
            return VideoCostAuthorization(tier: "pro", creditBucket: "standard_image_monthly")
        case .hd:
            return VideoCostAuthorization(tier: "pro", creditBucket: "premium_image_monthly")
        }
    }
}

private struct BackendImageResponse: Decodable {
    let code: Int
    let message: String?
    let data: BackendImageData?
}

private struct BackendImageData: Decodable {
    let image_urls: [String]?
    let image_url: String?
    let url: String?
    let reference_asset_id: String?

    var firstImageURL: String? {
        image_urls?.first ?? image_url ?? url
    }
}
