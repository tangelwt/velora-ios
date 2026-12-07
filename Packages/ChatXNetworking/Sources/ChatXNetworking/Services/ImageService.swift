import Foundation

public protocol ImageService: Sendable {
    func generate(_ request: ImageGenerateRequest) async throws -> ImageGenerateResponse
}
