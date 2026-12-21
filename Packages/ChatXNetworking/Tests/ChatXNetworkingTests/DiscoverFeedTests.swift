import Foundation
import XCTest
@testable import ChatXNetworking

final class DiscoverFeedTests: XCTestCase {
    func testSubmitPreservesPublicReviewTextLimitError() async throws {
        let service = service { request in
            XCTAssertEqual(request.url?.path, "/v1/companions/submit")
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(payload["visibility"] as? String, "public")
            XCTAssertEqual(payload["license_accepted_at"] as? String, "2026-01-01T00:00:00Z")
            let rejection = Data(#"{"code":413,"error_code":"COMPANION_REVIEW_TEXT_TOO_LARGE","message":"Character details are too long to review."}"#.utf8)
            return try Self.response(request, status: 413, body: rejection)
        }
        let draft = CompanionSubmitRequest(
            name: "Example", age: 25, subtitle: "A companion", tags: [], relationshipStyle: "Friend",
            promptProfile: "A long profile", avatarURL: "", roomScene: "room", voiceId: "voice",
            creatorDisplayName: "Creator", licenseAcceptedAt: Date(timeIntervalSince1970: 1767225600)
        )

        do {
            _ = try await service.submit(draft)
            XCTFail("Expected a review text limit error")
        } catch {
            XCTAssertEqual(error as? CreatorCompanionError, .reviewTextTooLarge)
        }
    }

    func testSnapshotPreservesFirstOccurrenceInServerOrderAcrossPages() throws {
        var snapshot = DiscoverFeedSnapshot(page: try page("feed", ids: ["ren", "aria", "ren"], next: "p2"))

        try snapshot.append(page("feed", ids: ["aria", "ivy", "haru", "ivy"], next: "p3"), after: "p2")

        XCTAssertEqual(snapshot.items.map(\.id), ["ren", "aria", "ivy", "haru"])
        XCTAssertEqual(snapshot.nextCursor, "p3")
    }

    func testFirstPageDecodesRotationOrderAndFractionalEndTime() async throws {
        let data = try Self.feedEnvelope("rotated", ids: ["grid", "hero", "new", "hot"], rotation: [
            "featured_id": "hero",
            "showcase_ids": ["hot", "new"],
            "ends_at": "2026-12-13T10:00:00.125Z"
        ])
        let service = service { request in
            try Self.response(request, body: data)
        }

        let page = try await service.discoverFeedPage(limit: 24, cursor: nil)

        XCTAssertEqual(page.rotation?.featuredID, "hero")
        XCTAssertEqual(page.rotation?.showcaseIDs, ["hot", "new"])
        XCTAssertEqual(page.rotation?.endsAt, Date(timeIntervalSince1970: 1_797_156_000.125))
        XCTAssertEqual(page.items.map(\.id), ["grid", "hero", "new", "hot"])
    }

    func testAppendingPageWithoutRotationPreservesFirstPageRotation() throws {
        let first = try page("feed", ids: ["hot", "grid"], next: "p2", rotation: [
            "featured_id": NSNull(),
            "showcase_ids": ["hot"],
            "ends_at": "2026-12-13T10:00:00Z"
        ])
        let second = try page("feed", ids: ["extra"])
        var snapshot = DiscoverFeedSnapshot(page: first)

        try snapshot.append(second, after: "p2")

        XCTAssertNil(second.rotation)
        XCTAssertNotNil(snapshot.rotation)
        XCTAssertNil(snapshot.rotation?.featuredID)
        XCTAssertEqual(snapshot.rotation?.showcaseIDs, ["hot"])
        XCTAssertEqual(snapshot.rotation?.endsAt, Date(timeIntervalSince1970: 1_797_156_000))
        XCTAssertEqual(snapshot.items.map(\.id), ["hot", "grid", "extra"])
    }

    func testRefreshReplacesOrderAndResetsDuplicateTracking() throws {
        var snapshot = DiscoverFeedSnapshot(page: try page("feed", ids: ["ren", "aria"], next: "p2"))
        try snapshot.append(page("feed", ids: ["ivy"]), after: "p2")

        snapshot = DiscoverFeedSnapshot(page: try page("fresh", ids: ["aria", "ren", "aria"], next: "p2"))
        try snapshot.append(page("fresh", ids: ["ivy"]), after: "p2")

        XCTAssertEqual(snapshot.feedID, "fresh")
        XCTAssertEqual(snapshot.items.map(\.id), ["aria", "ren", "ivy"])
    }

    func testSnapshotRejectsPagesFromAnotherFeedAndCyclicCursors() throws {
        var snapshot = DiscoverFeedSnapshot(page: try page("feed", ids: ["ren"], next: "p2"))
        XCTAssertThrowsError(try snapshot.append(page("swapped", ids: ["aria"]), after: "p2"))
        try snapshot.append(page("feed", ids: ["ivy"], next: "p3"), after: "p2")
        XCTAssertThrowsError(try snapshot.append(page("feed", ids: ["aria"], next: "p2"), after: "p3"))
        XCTAssertEqual(snapshot.items.map(\.id), ["ren", "ivy"])
        XCTAssertEqual(snapshot.nextCursor, "p3")
    }

    func testAuthenticatedV2PageDecodesBundledOfficialAndCommunityPayloadInServerOrder() async throws {
        // A subset of a gateway response recorded against PostgreSQL with synthetic roles.
        let data = Data(#"""
        {
          "code": 0,
          "data": {
            "feed_id": "snapshot",
            "items": [
              {"id": "aria", "is_official": true, "slot": "curated", "reason_code": "curated", "companion": null},
              {
                "id": "new-role", "is_official": false, "slot": "new", "reason_code": "newly_published",
                "companion": {
                  "id": "new-role", "name": "Discover Fixture 1", "age": 25, "subtitle": "Friend", "tags": [],
                  "relationship_style": "Friend", "prompt_profile": "A fictional adult role for local testing.",
                  "avatar_url": "", "room_scene": "custom_private_room", "voice_id": "Kore",
                  "creator_id": "creator-new", "creator_display_name": "Creator", "status": "published",
                  "is_official": false, "is_user_created": true, "like_count": 0, "usage_count": 0, "report_count": 0
                }
              },
              {
                "id": "legacy-role-45", "is_official": false, "slot": "ranked", "reason_code": null,
                "companion": {
                  "id": "legacy-role-45", "name": "Fixture Role 45", "age": 25, "subtitle": "", "tags": [],
                  "relationship_style": "Friend", "prompt_profile": "A synthetic Discover fixture.",
                  "avatar_url": "https://example.invalid/avatar.png", "room_scene": "custom_private_room", "voice_id": "Kore",
                  "creator_id": "creator-legacy", "creator_display_name": "Creator", "status": "published",
                  "is_official": false, "is_user_created": true, "like_count": 0, "usage_count": 0, "report_count": 0
                }
              }
            ],
            "next_cursor": null
          }
        }
        """#.utf8)
        let service = service { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v2/companions/feed")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query, [URLQueryItem(name: "limit", value: "24"), URLQueryItem(name: "cursor", value: "x+/= ?")])
            return try Self.response(request, body: data)
        }

        let page = try await service.discoverFeedPage(limit: 24, cursor: "x+/= ?")

        XCTAssertEqual(page.feedID, "snapshot")
        XCTAssertEqual(page.items.map(\.id), ["aria", "new-role", "legacy-role-45"])
        XCTAssertEqual(page.items.map(\.reason), [.curated, .newlyPublished, nil])
        XCTAssertEqual(page.items.map(\.slot), [.curated, .new, .ranked])
        XCTAssertTrue(page.items[0].isOfficial)
        XCTAssertNil(page.items[0].companion)
        XCTAssertEqual(page.items[1].companion?.name, "Discover Fixture 1")
        XCTAssertEqual(page.items[2].companion?.avatarURL, "https://example.invalid/avatar.png")
        XCTAssertNil(page.nextCursor)
    }

    func testV2EmptyPageDoesNotFallBack() async throws {
        let data = try Self.feedEnvelope("v2-empty")
        let service = service { request in
            XCTAssertEqual(request.url?.path, "/v2/companions/feed")
            return try Self.response(request, body: data)
        }

        guard case let .server(page) = try await service.initialDiscoverPage(limit: 24) else {
            return XCTFail("A successful empty V2 page must remain authoritative")
        }
        XCTAssertEqual(page.feedID, "v2-empty")
        XCTAssertTrue(page.items.isEmpty)
    }

    func testLegacy404UsesV1AndAcceptsUnpagedOldGatewayResponse() async throws {
        let service = service { request in
            if request.url?.path == "/v2/companions/feed" {
                return try Self.response(request, status: 404, body: Data())
            }
            XCTAssertEqual(request.url?.path, "/v1/companions/ranking")
            XCTAssertTrue(request.url?.query?.contains("paged=1") == true)
            return try Self.response(request, body: Data(#"{"code":0,"data":{"companions":[]}}"#.utf8))
        }

        guard case let .legacy(page) = try await service.initialDiscoverPage(limit: 24) else {
            return XCTFail("A 404 from the V2 route must switch to V1")
        }
        XCTAssertTrue(page.companions.isEmpty)
        XCTAssertNil(page.nextCursor)
    }

    func testV2ServerFailureIsSurfacedSoCurrentSnapshotCanStayVisible() async throws {
        let service = service { request in
            XCTAssertEqual(request.url?.path, "/v2/companions/feed")
            return try Self.response(request, status: 503, body: Data())
        }

        do {
            _ = try await service.initialDiscoverPage(limit: 24)
            XCTFail("A failed V2 refresh must surface its error")
        } catch {
            XCTAssertEqual(error as? CreatorCompanionError, .httpError(503))
        }
    }

    func testEventTransportOnlySendsFeedAndCompanionIdentifiersAndEventTypes() async throws {
        let service = service { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v2/companions/events")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(Set(payload.keys), ["feed_id", "events"])
            XCTAssertEqual(payload["feed_id"] as? String, "original-feed")
            XCTAssertEqual(payload["events"] as? [[String: String]], [
                ["companion_id": "ciel-id", "type": "open"],
                ["companion_id": "ciel-id", "type": "chat_start"]
            ])
            return try Self.response(request, body: Data(#"{"code":0,"data":{"accepted":2}}"#.utf8))
        }

        try await service.recordDiscoverEvents(feedID: "original-feed", events: [
            DiscoverFeedEvent(companionID: "ciel-id", type: .open),
            DiscoverFeedEvent(companionID: "ciel-id", type: .chatStart)
        ])
    }

    private func page(
        _ feedID: String, ids: [String], next: String? = nil, rotation: [String: Any]? = nil
    ) throws -> DiscoverFeedPage {
        let envelope = try JSONSerialization.jsonObject(
            with: Self.feedEnvelope(feedID, ids: ids, next: next, rotation: rotation)
        )
        let payload = try XCTUnwrap((envelope as? [String: Any])?["data"])
        return try JSONDecoder().decode(DiscoverFeedPage.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private static func feedEnvelope(
        _ feedID: String, ids: [String] = [], next: String? = nil, rotation: [String: Any]? = nil
    ) throws -> Data {
        let items = ids.map { id -> [String: Any] in
            ["id": id, "is_official": true, "slot": "ranked", "reason_code": NSNull(), "companion": NSNull()]
        }
        var data: [String: Any] = ["feed_id": feedID, "items": items, "next_cursor": next as Any? ?? NSNull()]
        data["rotation"] = rotation
        return try JSONSerialization.data(withJSONObject: ["code": 0, "data": data])
    }

    private func service(
        performRequest: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) -> BackendCreatorCompanionService {
        BackendCreatorCompanionService(
            baseURL: URL(string: "https://example.test")!,
            authorizationHeader: { "Bearer test-session" },
            performRequest: performRequest
        )
    }

    private static func response(
        _ request: URLRequest, status: Int = 200, body: Data
    ) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        return (body, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}
