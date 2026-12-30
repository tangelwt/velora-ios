import XCTest
@testable import ChatXCore

final class MemoryJournalTests: XCTestCase {
    let anchor = Date(timeIntervalSince1970: 1_800_000_000)
    var recent: [MemoryItem] {
        (0..<23).map { MemoryItem(text: "Detail \($0)", createdAt: anchor.addingTimeInterval(Double($0))) }
    }

    func testTwentyCompletedTurnsThenReferenceOnlyRecap() throws {
        let old = MemoryItem(text: "First interview at the bakery", createdAt: anchor.addingTimeInterval(-300))
        let second = MemoryItem(text: "Job offer pending", createdAt: anchor.addingTimeInterval(-200))
        var journal = MemoryJournal()
        let group = journal.completeTurn()
        journal.record(old.id, in: group)
        for _ in 1..<19 { _ = journal.completeTurn() }
        let items = recent + [old, second]
        XCTAssertFalse(journal.prompt(items: items, layered: false, query: "last time we talked").contains { $0.text.contains("bakery") })
        XCTAssertEqual(journal.completeTurn(), group)
        XCTAssertEqual(journal.completeTurn(), group+1)
        journal.record(second.id, in: group) // slow extraction
        let saved = try JSONEncoder().encode(journal)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("bakery"))
        let reopened = try JSONDecoder().decode(MemoryJournal.self, from: saved)
        let output = reopened.prompt(items: items, layered: false, query: "我今天转正了")
        XCTAssertEqual(output.count, 20)
        XCTAssertEqual(output.filter { $0.text.contains("bakery") && $0.text.contains("Job offer") }.count, 1)
        XCTAssertFalse(reopened.prompt(items: items, layered: false, query: "tea").contains { $0.id == old.id })
    }

    func testEditsAndDeletesCannotReplayOldText() {
        var journal = MemoryJournal()
        var old = MemoryItem(text:"secret interview",createdAt:anchor.addingTimeInterval(-200))
        for _ in 0..<20 { _ = journal.completeTurn() }
        journal.record(old.id, in: 0)
        old.text = "Coffee plan"
        let corrected = journal.prompt(items:recent + [old],layered:false,query:"last time we talked")
        XCTAssertTrue(corrected.contains { $0.text.contains("Coffee plan") })
        XCTAssertFalse(corrected.contains { $0.text.contains("secret") })
        XCTAssertFalse(journal.prompt(items:recent,layered:false,query:"last time we talked").contains { $0.id == old.id })
        journal.forget([old.id])
        XCTAssertFalse(journal.prompt(items:recent+[old],layered:false,query:"last time we talked").contains { $0.id == old.id })
    }

    func testTopicRetrievalWithoutIndexAndNoPrivateSignals() {
        let old = MemoryItem(text: "曾经面试时很紧张",createdAt:anchor.addingTimeInterval(-86400))
        let signal = MemoryItem(text:"[Shared signal] 面试 → secret")
        let journal = MemoryJournal()
        let picks = journal.prompt(items:recent+[old,signal],layered:false,query:"I passed probation")
        XCTAssertTrue(picks.contains { $0.id == old.id })
        XCTAssertFalse(picks.contains { $0.id == signal.id })
        XCTAssertEqual(picks.count, 20)
    }

    func testPastDatesOnlyWhenRequested() throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT:0))
        let old = MemoryItem(text:"Museum", createdAt:try XCTUnwrap(calendar.date(byAdding:.year,value:-1,to:anchor)))
        let month = MemoryItem(text:"Park",createdAt:try XCTUnwrap(calendar.date(byAdding:.month,value:-1,to:anchor)))
        let journal = MemoryJournal()
        func recall(_ q:String) -> [UUID] {
            journal.prompt(items:recent+[old,month],layered:false,query:q,now:anchor,calendar:calendar).map(\.id)
        }
        XCTAssertTrue(recall("去年今天").contains(old.id))
        XCTAssertFalse(recall("去年今天").contains(month.id))
        XCTAssertTrue(recall("上个月我们聊了什么").contains(month.id))
        XCTAssertFalse(recall("Hello").contains(old.id))
    }

    func testLayerQuotasAndExplicitUserNotesArePreserved() {
        let notes = recent.map { MemoryItem(text:$0.text,createdAt:$0.createdAt,source:.user) }
        let event = MemoryItem(text:"Interview at the studio")
        let result = MemoryJournal().prompt(items:notes+[event],layered:true,query:"job offer")
        XCTAssertEqual(result.filter { $0.source == .user }.count,8)
        XCTAssertTrue(result.contains { $0.id == event.id })
    }
}
