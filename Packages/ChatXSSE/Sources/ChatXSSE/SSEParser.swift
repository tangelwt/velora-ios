import Foundation

/// A WHATWG-conformant `text/event-stream` parser.
///
/// Implements the dispatch rules from the WHATWG HTML spec, §9.2.6 ("Server-Sent Events").
/// Designed for incremental feeding from an `URLSession.bytes(for:)` AsyncSequence as
/// well as one-shot parsing of a complete byte buffer (Property 33 round-trip uses
/// the latter).
///
/// Lines are separated by U+000A (LF), U+000D (CR), or the pair CR LF.
/// A blank line dispatches the accumulated buffers into an `SSEEvent`.
/// Unknown / malformed field lines are ignored per spec — a malformed line never
/// aborts the stream (Requirement 16.2.4, Property 33 second clause).
public struct SSEParser: Sendable {

    public init() {}

    /// Parse a complete byte buffer into a list of dispatched events.
    public func parse(_ data: Data) -> [SSEEvent] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return parse(text)
    }

    /// Parse a complete UTF-8 string into a list of dispatched events.
    public func parse(_ text: String) -> [SSEEvent] {
        var events: [SSEEvent] = []
        var state = State()

        // Split on the SSE line terminators per spec: CRLF, LF, or CR.
        // We do this manually to preserve empty lines (which trigger dispatch).
        let lines = splitSSELines(text)

        for line in lines {
            if line.isEmpty {
                if let dispatched = state.dispatch() {
                    events.append(dispatched)
                }
                state.resetForNextEvent()
                continue
            }

            // A line starting with ":" is a comment per spec — ignored.
            if line.first == ":" { continue }

            // Field name and value are separated by the first ":".
            // Per spec, an optional single space after ":" is consumed.
            let (field, value) = parseField(line)

            switch field {
            case "event":
                state.eventBuffer = value
            case "data":
                if state.dataBuffer.isEmpty {
                    state.dataBuffer = value
                } else {
                    state.dataBuffer.append("\n")
                    state.dataBuffer.append(value)
                }
            case "id":
                // U+0000 NULL bytes invalidate the id field per spec.
                if !value.contains("\0") {
                    state.lastId = value
                }
            case "retry":
                if let v = Int(value), v >= 0 {
                    state.retry = v
                }
            default:
                // Malformed / unknown field → ignore (Property 33).
                break
            }
        }
        // The final dispatch is conditional: per WHATWG, a trailing dispatch only happens
        // on a blank line. Pretty-printer always appends one to ensure the last event is
        // emitted (see SSEPrettyPrinter).
        return events
    }

    private struct State {
        var eventBuffer: String = "message"
        var dataBuffer:  String = ""
        var lastId:      String? = nil
        var retry:       Int? = nil

        mutating func dispatch() -> SSEEvent? {
            // Per spec: if the data buffer is empty, do not dispatch the event.
            if dataBuffer.isEmpty { return nil }
            // Per spec: if the data buffer ends with a single "\n" (terminating LF), strip it.
            var d = dataBuffer
            if d.hasSuffix("\n") { d.removeLast() }
            return SSEEvent(event: eventBuffer, data: d, id: lastId, retry: retry)
        }

        mutating func resetForNextEvent() {
            eventBuffer = "message"
            dataBuffer  = ""
            // lastId and retry persist across events per WHATWG.
        }
    }

    /// Split a string on SSE line terminators, returning each line WITHOUT the terminator.
    private func splitSSELines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var iter = text.unicodeScalars.makeIterator()

        // We need lookahead for "CR LF". Using a small buffer.
        var pending: Unicode.Scalar? = nil

        func nextScalar() -> Unicode.Scalar? {
            if let p = pending { pending = nil; return p }
            return iter.next()
        }

        while let scalar = nextScalar() {
            switch scalar.value {
            case 0x0A: // LF
                lines.append(String(current))
                current.removeAll(keepingCapacity: true)
            case 0x0D: // CR — consume optional following LF
                lines.append(String(current))
                current.removeAll(keepingCapacity: true)
                if let next = iter.next() {
                    if next.value == 0x0A {
                        // CRLF — already consumed by appending above
                    } else {
                        pending = next
                    }
                }
            default:
                current.append(scalar)
            }
        }
        // Final line (no trailing newline)
        if !current.isEmpty {
            lines.append(String(current))
        }
        return lines
    }

    /// Parse a non-empty SSE field line into (field, value).
    private func parseField(_ line: String) -> (String, String) {
        if let colonIdx = line.firstIndex(of: ":") {
            let field = String(line[line.startIndex..<colonIdx])
            var valueStart = line.index(after: colonIdx)
            // One optional leading space after ":" is consumed per spec.
            if valueStart < line.endIndex, line[valueStart] == " " {
                valueStart = line.index(after: valueStart)
            }
            let value = String(line[valueStart..<line.endIndex])
            return (field, value)
        } else {
            // A line with no ":" is treated as a field with empty value.
            return (line, "")
        }
    }
}
