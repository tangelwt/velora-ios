import Foundation

/// A single chunk in a streaming TTS response.
public enum TTSChunk: Sendable {
    case pcm(Data, sampleRate: Int, channels: Int)
    case end
}

public protocol TTSService: Sendable {
    /// Stream PCM chunks back as they're produced. Aim for first byte ≤500ms after
    /// request open (Requirement 11.2.1).
    func synthesizeStream(text: String, voice: String, speed: Double)
        -> AsyncThrowingStream<TTSChunk, Error>
}
