import Foundation

/// Serialize a list of `SSEEvent`s into a valid `text/event-stream` byte sequence.
///
/// Property 33 contract: `parse(prettyPrint(E)) == E` under field equality, for every
/// valid event list E. The printer always emits a trailing blank line to guarantee
/// the final event dispatches.
public struct SSEPrettyPrinter: Sendable {

    public init() {}

    public func prettyPrint(_ events: [SSEEvent]) -> String {
        var out = ""
        for ev in events {
            // event: only emit if non-default ("message")
            if ev.event != "message" {
                out.append("event: ")
                out.append(ev.event)
                out.append("\n")
            }
            // id: if present
            if let id = ev.id {
                out.append("id: ")
                out.append(id)
                out.append("\n")
            }
            // retry: if present
            if let r = ev.retry {
                out.append("retry: ")
                out.append(String(r))
                out.append("\n")
            }
            // data: split on "\n" so each line is a separate `data:` field per spec.
            // The empty-data case is handled by emitting a single `data:` line so the
            // event still dispatches on round-trip; but we treat an empty string
            // identically to "no event" — empty data means no dispatch on parse, so
            // the printer represents an empty event with literally `data:\n`.
            for line in ev.data.split(separator: "\n", omittingEmptySubsequences: false) {
                out.append("data: ")
                out.append(String(line))
                out.append("\n")
            }
            // Blank line terminates the event.
            out.append("\n")
        }
        return out
    }

    public func prettyPrintData(_ events: [SSEEvent]) -> Data {
        Data(prettyPrint(events).utf8)
    }
}
