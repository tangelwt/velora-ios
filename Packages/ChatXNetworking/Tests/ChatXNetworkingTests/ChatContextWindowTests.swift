import Foundation
import XCTest
@testable import ChatXNetworking

final class ChatContextWindowTests: XCTestCase {
    func testLiveThreadBeyondTwoHundredAndCurrentPhoto() throws {
        let history = (0..<300).map { ChatMessageDTO(role: $0 % 2 == 0 ? .user : .assistant, content: String($0)) }
        let current = ChatMessageDTO(role: .user, content: "now", imageBase64: "jpeg")
        let batch = try ChatContextWindow.select(history + [current], system: "persona")
        XCTAssertEqual(batch.count, 61)
        XCTAssertEqual(batch.first?.content, "240")
        XCTAssertEqual(batch.last, current)
    }

    func testCharacterLimitsUseGatewayUTF16AndRetainInstructions() throws {
        let rule = ChatMessageDTO(role: .system, content: "A")
        let old = ChatMessageDTO(role: .assistant, content: String(repeating: "🌊", count: 80_000))
        let current = ChatMessageDTO(role: .user, content: "yes")
        XCTAssertEqual(try ChatContextWindow.select([rule, old, current], system: "persona"), [rule, current])
        XCTAssertThrowsError(try ChatContextWindow.select([old], system: "A"))
        XCTAssertThrowsError(try ChatContextWindow.select([rule], system: String(repeating: "B", count: 48_000)))
        XCTAssertTrue(try ChatContextWindow.select([], system: "opening").isEmpty)
    }

    func testByteBudgetDoesNotDropPhotoOrInstructions() throws {
        let system = ["role":"system","content":"rules"]
        let prior = ["role":"assistant","content":String(repeating:"x",count:120_000)]
        let photo = ["role":"user","content":String(repeating:"x",count:900_000)]
        let data = try ChatContextWindow.encode([:],messages:[system,prior,photo])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        XCTAssertEqual(object["messages"] as? [[String:String]], [system,photo])
        XCTAssertThrowsError(try ChatContextWindow.encode(["extra":prior],messages:[system,photo]))
    }
}
