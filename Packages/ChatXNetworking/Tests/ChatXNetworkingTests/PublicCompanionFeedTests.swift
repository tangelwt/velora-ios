import XCTest
@testable import ChatXNetworking

final class PublicCompanionFeedTests: XCTestCase {
    func testRefreshKeepsExistingPositionsUpdatesAvatarAndAppendsNewRoles() {
        let first = companion("first")
        let second = companion("second")
        let updated = companion("first", avatar: "https://example.test/new.jpg")
        let added = companion("added")

        let merged = PublicCompanionFeed.merge(
            cached: [first, second], fetched: [added, second, updated], isComplete: true
        )

        XCTAssertEqual(merged, [updated, second, added])
    }

    func testPartialResponseKeepsMissingRolesAndRemovesExplicitlyHiddenRoles() {
        let first = companion("first")
        let second = companion("second")
        let hidden = companion("second", status: "hidden")
        let added = companion("added")

        XCTAssertEqual(PublicCompanionFeed.merge(
            cached: [first, second], fetched: [added, hidden, added], isComplete: false
        ), [first, added])
        XCTAssertEqual(PublicCompanionFeed.merge(
            cached: [first, second], fetched: [added], isComplete: true
        ), [added])
    }

    private func companion(
        _ id: String, status: String = "published", avatar: String = ""
    ) -> PublicCompanionDTO {
        PublicCompanionDTO(
            id: id, name: "Same display name", age: 28, subtitle: "", tags: [],
            relationshipStyle: "Friend", promptProfile: "An adult companion", avatarURL: avatar,
            roomScene: "", voiceId: "", creatorId: "creator-\(id)", creatorDisplayName: "Creator",
            status: status, isOfficial: false, isUserCreated: true,
            likeCount: 0, usageCount: 0, reportCount: 0
        )
    }
}
