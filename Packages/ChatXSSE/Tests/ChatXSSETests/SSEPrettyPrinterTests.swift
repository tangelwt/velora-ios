import XCTest
@testable import ChatXSSE

final class SSEPrettyPrinterTests: XCTestCase {

    func test_default_event_field_name_is_omitted() {
        let s = SSEPrettyPrinter().prettyPrint([SSEEvent(data: "x")])
        XCTAssertFalse(s.contains("event:"))
        XCTAssertTrue(s.contains("data: x"))
    }

    func test_named_event_emits_event_field() {
        let s = SSEPrettyPrinter().prettyPrint([SSEEvent(event: "delta", data: "x")])
        XCTAssertTrue(s.hasPrefix("event: delta\n"))
    }

    func test_multiline_data_splits_across_data_lines() {
        let s = SSEPrettyPrinter().prettyPrint([SSEEvent(data: "a\nb\nc")])
        XCTAssertEqual(s, "data: a\ndata: b\ndata: c\n\n")
    }

    func test_id_and_retry_emitted_in_order() {
        let s = SSEPrettyPrinter().prettyPrint([SSEEvent(data: "x", id: "42", retry: 1000)])
        // event-default omitted, then id, then retry, then data, then dispatch blank
        XCTAssertEqual(s, "id: 42\nretry: 1000\ndata: x\n\n")
    }
}
