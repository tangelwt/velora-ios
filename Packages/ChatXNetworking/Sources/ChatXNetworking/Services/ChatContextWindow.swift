import Foundation

/// A disk cache limit does not bound a still-open thread. Apply this just
/// before serialization so voice, image, regeneration and text all agree.
enum ChatContextWindow {
    static func select(_ messages: [ChatMessageDTO], system: String) throws -> [ChatMessageDTO] {
        let instructions = messages.prefix { $0.role == .system }
        let systemUnits = instructions.reduce(system.utf16.count) { $0 + $1.content.utf16.count }
        guard instructions.count < 4, systemUnits <= 48_000 else { throw LLMError.httpError(413) }
        var available = 160_000 - systemUnits
        var recent: [ChatMessageDTO] = []
        for message in messages.dropFirst(instructions.count).suffix(61).reversed() {
            let length = message.content.utf16.count
            if length > available {
                // Never send an older user utterance in place of the current one.
                if recent.isEmpty { throw LLMError.httpError(413) }
                break
            }
            recent.append(message)
            available -= length
        }
        return Array(instructions) + recent.reversed()
    }

    // The wire limit includes JSON escaping, the signed transaction and JPEG.
    // Drop history first. Never silently truncate the current text or photo.
    static func encode(_ body: [String: Any], messages: [[String: Any]]) throws -> Data {
        var body = body
        var rows = messages
        let keep = rows.prefix { $0["role"] as? String == "system" }.count
        while true {
            body["messages"] = rows
            let data = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
            if data.count <= 1_000_000 { return data }
            let history = rows.count - keep - 1
            guard history > 0 else { throw LLMError.httpError(413) }
            rows.removeSubrange(keep..<(keep + max(history / 2, 1)))
        }
    }
}
