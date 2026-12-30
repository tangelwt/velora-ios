import Foundation

// Shared service error types. These previously lived inside the retired
// DeepSeek/Jimeng provider files (deleted 2026-07-23 pre-launch cleanup);
// the Backend* gateway services still throw them.

public enum LLMError: Error, LocalizedError {
    /// Carries what actually arrived so a failure can be diagnosed from the
    /// message alone instead of guessing.
    case invalidResponse(detail: String = "")
    case httpError(Int)

    /// Without LocalizedError, `localizedDescription` falls back to Foundation's
    /// generic text plus the raw case index — users were shown
    /// "The operation couldn't be completed. (ChatXNetworking.LLMError error 0.)"
    /// on a call screen (owner report 2026-07-28).
    public var errorDescription: String? {
        switch self {
        case .invalidResponse(let detail):
            return detail.isEmpty
                ? "The server sent a response Velora couldn't read."
                : "The server sent a response Velora couldn't read (\(detail))."
        case .httpError(413):
            return "This message or image is too large. Shorten the text or choose a smaller photo."
        case .httpError(let code):
            return "The server rejected the request (HTTP \(code))."
        }
    }
}

public enum ImageError: Error {
    case invalidURL
    case httpError(Int)
    case insufficientEnergy
    case generationFailed(String)
}

public enum VideoError: Error {
    case invalidURL
    case httpError(Int)
    case invalidResponse
    case submitFailed(String)
}
