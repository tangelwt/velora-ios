import XCTest
@testable import ChatXSSE

final class SSEParserBasicsTests: XCTestCase {

    // MARK: WHATWG conformance — examples from the spec

    func test_simple_data_only_event() {
        let stream = "data: hello\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(event: "message", data: "hello")])
    }

    func test_named_event() {
        let stream = "event: ping\ndata: x\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(event: "ping", data: "x")])
    }

    func test_multiline_data_joined_with_newline() {
        let stream = "data: line1\ndata: line2\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(data: "line1\nline2")])
    }

    func test_id_and_retry_fields() {
        let stream = "id: 42\nretry: 5000\ndata: x\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(data: "x", id: "42", retry: 5000)])
    }

    func test_two_consecutive_events_without_dispatch_blanks() {
        // Spec: two events separated by exactly one blank line.
        let stream = "data: one\n\ndata: two\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(data: "one"), SSEEvent(data: "two")])
    }

    func test_comment_lines_are_ignored() {
        let stream = ":heartbeat\ndata: x\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(data: "x")])
    }

    func test_unknown_field_is_ignored() {
        let stream = "potato: 9000\ndata: x\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(data: "x")])
    }

    func test_event_without_data_is_not_dispatched() {
        // Per spec: empty data buffer → no dispatch.
        let stream = "event: foo\n\ndata: y\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(event: "message", data: "y")])
    }

    func test_id_persists_across_events() {
        let stream = """
        id: 1
        data: a

        data: b


        """ // last empty line ensures dispatch
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].id, "1")
        XCTAssertEqual(events[1].id, "1") // persisted per WHATWG
    }

    func test_crlf_and_cr_line_terminators() {
        let stream = "data: a\r\ndata: b\r\n\r\n"
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events, [SSEEvent(data: "a\nb")])

        let crStream = "data: a\rdata: b\r\r"
        let crEvents = SSEParser().parse(crStream)
        XCTAssertEqual(crEvents, [SSEEvent(data: "a\nb")])
    }

    func test_optional_single_space_after_colon_is_consumed() {
        // "data:hello" is valid; "data: hello" is also valid; the extra space is stripped.
        let s1 = "data:no_space\n\n"
        let s2 = "data: with_space\n\n"
        XCTAssertEqual(SSEParser().parse(s1), [SSEEvent(data: "no_space")])
        XCTAssertEqual(SSEParser().parse(s2), [SSEEvent(data: "with_space")])
    }

    func test_id_with_null_byte_is_rejected_per_spec() {
        let stream = "id: abc\u{0000}xyz\ndata: y\n\n"
        let events = SSEParser().parse(stream)
        XCTAssertNil(events.first?.id, "id must reject NULL-containing values per spec")
    }

    // MARK: Property 33 second clause — malformed lines are skipped, not aborted

    func test_malformed_lines_do_not_abort_stream() {
        let stream = """
        data: first event
        \u{007F}\u{007F}\u{007F}garbage
        data: still works

        data: second event


        """
        let events = SSEParser().parse(stream)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events[0].data, "first event\nstill works")
        XCTAssertEqual(events[1].data, "second event")
    }
}
