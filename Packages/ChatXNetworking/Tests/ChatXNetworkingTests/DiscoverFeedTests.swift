import Foundation
import XCTest
@testable import ChatXNetworking

final class DiscoverFeedTests: XCTestCase {
    func testSnapshotPreservesFirstOccurrenceInServerOrderAcrossPages() throws {
        var snapshot = DiscoverFeedSnapshot(page: try page("feed", ids: ["ren", "aria", "ren"], next: "p2"))

        try snapshot.append(page("feed", ids: ["aria", "ivy", "haru", "ivy"], next: "p3"), after: "p2")

        XCTAssertEqual(snapshot.items.map(\.id), ["ren", "aria", "ivy", "haru"])
        XCTAssertEqual(snapshot.nextCursor, "p3")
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
        let community = PublicCompanionDTO(
            id: "ciel-id", name: "Ciel", age: 25, subtitle: "", tags: [], relationshipStyle: "Friend",
            promptProfile: "A friendly adult", avatarURL: "https://example.test/ciel.jpg", roomScene: "",
            voiceId: "", creatorId: "creator", creatorDisplayName: "Creator", status: "published",
            isOfficial: false, isUserCreated: true, likeCount: 0, usageCount: 0, reportCount: 0
        )
        let data = try JSONSerialization.data(withJSONObject: [
            "code": 0,
            "data": [
                "feed_id": "snapshot",
                "next_cursor": NSNull(),
                "items": [
                    [
                        "id": community.id, "is_official": false, "slot": "new",
                        "reason_code": "newly_published",
                        "companion": try JSONSerialization.jsonObject(with: JSONEncoder().encode(community))
                    ],
                    ["id": "aria", "is_official": true, "slot": "curated", "reason_code": "curated", "companion": NSNull()],
                    ["id": "ren", "is_official": true, "slot": "ranked", "reason_code": NSNull(), "companion": NSNull()]
                ]
            ]
        ])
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
        XCTAssertEqual(page.items.map(\.id), ["ciel-id", "aria", "ren"])
        XCTAssertEqual(page.items.map(\.reason), [.newlyPublished, .curated, nil])
        XCTAssertEqual(page.items.map(\.slot), [.new, .curated, .ranked])
        XCTAssertEqual(page.items.first?.companion, community)
        XCTAssertTrue(page.items[1].isOfficial)
        XCTAssertNil(page.items[1].companion)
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

    private func page(_ feedID: String, ids: [String], next: String? = nil) throws -> DiscoverFeedPage {
        let envelope = try JSONSerialization.jsonObject(with: Self.feedEnvelope(feedID, ids: ids, next: next))
        let payload = try XCTUnwrap((envelope as? [String: Any])?["data"])
        return try JSONDecoder().decode(DiscoverFeedPage.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private static func feedEnvelope(_ feedID: String, ids: [String] = [], next: String? = nil) throws -> Data {
        let items = ids.map { id -> [String: Any] in
            ["id": id, "is_official": true, "slot": "ranked", "reason_code": NSNull(), "companion": NSNull()]
        }
        return try JSONSerialization.data(withJSONObject: [
            "code": 0,
            "data": ["feed_id": feedID, "items": items, "next_cursor": next as Any? ?? NSNull()]
        ])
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
