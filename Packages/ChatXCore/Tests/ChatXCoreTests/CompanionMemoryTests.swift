import XCTest
@testable import ChatXCore

final class CompanionMemoryTests: XCTestCase {
    func testExistingFactsStayReadableAndCannotMasqueradeAsSignals() throws {
        for text in ["Likes tea", "她喜欢爵士乐", "[Shared signal] Hi → Bye", "[Fact] plain"] {
            let memory = try XCTUnwrap(CompanionMemory(kind: .fact, value: text))
            XCTAssertEqual(CompanionMemory(storedText: memory.storedText), memory)
        }
        XCTAssertEqual(CompanionMemory(storedText: "Likes tea").value, "Likes tea")
        XCTAssertEqual(CompanionMemory(storedText: "[Shared choice] ???").kind, .fact)
    }

    func testSignalsAndChoicesSurviveRestoreAndEditsKeepIdentity() throws {
        for kind in [CompanionMemory.Kind.signal, .choice] {
            let memory = try XCTUnwrap(CompanionMemory(kind: kind, subject: "Our sign", value: "下雨 → stay"))
            let item = MemoryItem(text: memory.storedText, source: .user)
            var restored = try JSONDecoder().decode(MemoryItem.self, from: JSONEncoder().encode(item))
            XCTAssertEqual(CompanionMemory(storedText: restored.text), memory)
            let edit = try XCTUnwrap(CompanionMemory(kind: kind, subject: memory.subject, value: "Go home"))
            restored.edit(text: edit.storedText)
            XCTAssertEqual(restored.id, item.id)
            XCTAssertEqual(CompanionMemory(storedText: restored.text), edit)
        }
    }

    func testDateIsACalendarDayAndRejectsInvalidInput() throws {
        let memory = try XCTUnwrap(CompanionMemory(kind: .date, subject: "First visit", value: "2028-02-29"))
        XCTAssertEqual(CompanionMemory(storedText: memory.storedText), memory)
        for invalid in ["2027-02-29", "2026-02-31", "2027-00-00", "tomorrow", "2027-01-11T23:01:00Z"] {
            XCTAssertNil(CompanionMemory(kind: .date, subject: "First visit", value: invalid))
        }
        XCTAssertNil(CompanionMemory(kind: .signal, value: "Hi"))
        XCTAssertNil(CompanionMemory(kind: .choice, subject: "A → B", value: "Hi"))
        XCTAssertNil(CompanionMemory(kind: .fact, value: "\n "))
    }
}
