import Foundation
import XCTest
@testable import ChatXNetworking

final class ProactiveServiceTests: XCTestCase {
    func testAuthenticatedPreferencesPreserveAccountOptOutRegardlessOfEligibility() async throws {
        let service = service { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v2/proactive/preferences")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
            return try Self.response(request, json: #"{"code":0,"data":{"status":"disabled","companion_id":null,"companion_name":null,"disabled_companion_ids":["ren"],"eligible":true,"device_registered":false,"notifications_muted":true}}"#)
        }

        let result = try await service.preferences()

        XCTAssertEqual(result?.status, .disabled)
        XCTAssertEqual(result?.canOfferConsent, false)
        XCTAssertEqual(result?.disabledCompanionIDs, ["ren"])
        XCTAssertEqual(result?.deviceRegistered, false)
        XCTAssertEqual(result?.notificationsMuted, true)
    }

    func testOnlyMissingPreferencesEndpointEnablesLegacyMode() async throws {
        let missing = service { request in try Self.response(request, status: 404) }
        let missingResult = try await missing.preferences()
        XCTAssertNil(missingResult)

        let unavailable = service { request in try Self.response(request, status: 503) }
        do {
            _ = try await unavailable.preferences()
            XCTFail("A server outage must not fall back to legacy controls")
        } catch ProactiveError.serverError(503) {
        }
    }

    func testEnableSendsOneRoleAndReturnsServerSelection() async throws {
        let service = service { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v2/proactive/preferences")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Velora-Expected-Account"), "account-id")
            let body = try XCTUnwrap(request.httpBody)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["action", "companion", "style"])
            XCTAssertEqual(object["action"] as? String, "enable")
            XCTAssertEqual(object["style"] as? String, "cool")
            XCTAssertEqual(object["companion"] as? [String: String], [
                "id": "ren", "name": "Ren", "personality": "Warm", "voice_id": "voice"
            ])
            return try Self.response(request, json: #"{"code":0,"data":{"status":"enabled","companion_id":"ren","companion_name":"Ren","disabled_companion_ids":[],"eligible":true,"device_registered":false,"notifications_muted":false}}"#)
        }

        let result = try await service.updatePreferences(.enable(
            ProactiveCompanion(id: "ren", name: "Ren", personality: "Warm", voiceID: "voice"), style: "cool"
        ), expectedAccount: "account-id")

        XCTAssertEqual(result.companionID, "ren")
        XCTAssertEqual(result.companionName, "Ren")
        XCTAssertFalse(result.canOfferConsent)
    }

    func testDisableActionsUseDistinctPayloads() async throws {
        let actions: [(ProactivePreferenceAction, [String: String])] = [
            (.disable, ["action": "disable"]),
            (.disableRole("ren"), ["action": "disable_role", "companion_id": "ren"])
        ]
        for (action, expected) in actions {
            let service = service { request in
                let body = try XCTUnwrap(request.httpBody)
                XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], expected)
                return try Self.response(request, json: #"{"code":0,"data":{"status":"disabled","companion_id":null,"companion_name":null,"disabled_companion_ids":["ren"],"eligible":true,"device_registered":false,"notifications_muted":false}}"#)
            }
            let result = try await service.updatePreferences(action)
            XCTAssertEqual(result.status, .disabled)
        }
    }

    func testPushAndFetchedMessagesShareCanonicalIDAndDecodeLegacyPhoto() async throws {
        let service = service { request in
            XCTAssertEqual(request.url?.path, "/v1/proactive/messages")
            return try Self.response(request, json: #"{"code":0,"data":{"messages":[{"id":"0B305F8E-A7AA-48A2-A713-7448D3690A73","content":"hello","media_type":"photo","sent_at":"2026-12-08T12:07:00.123Z","image_url":"https://example.test/image"}]}}"#)
        }
        let result = try await service.fetchProactiveMessages(userId: "user", companionId: "ren")
        let fetched = try XCTUnwrap(result.first)
        let push = try XCTUnwrap(ProactivePushPayload([
            "velora": ["message_id": fetched.id.lowercased(), "companion_id": "ren", "user_id": "account-id"]
        ]))

        XCTAssertEqual(fetched.canonicalID, push.messageID)
        XCTAssertEqual(fetched.image_url, "https://example.test/image")
        XCTAssertEqual(push.companionID, "ren")
        XCTAssertNil(push.content)
        XCTAssertEqual(push.recipientID, "account-id")
        let legacy = ProactivePushPayload(["velora": ["companion_id": "ren", "message": "hello"]])
        XCTAssertEqual(legacy?.content, "hello")
        XCTAssertNil(legacy?.messageID)
        XCTAssertNil(ProactivePushPayload(["velora": ["companion_id": "ren"]]))
    }

    func testOnlyUnidentifiedLegacyMessagesUseContentAndTimeForDeduplication() {
        let delivery = Date(timeIntervalSince1970: 1_766_000_000)
        let first = ProactiveMessageIdentity(id: "first", content: "hello", date: delivery)
        let duplicate = ProactiveMessageIdentity(id: "first", content: "hello", date: delivery.addingTimeInterval(10))
        let separate = ProactiveMessageIdentity(id: "second", content: "hello", date: delivery.addingTimeInterval(10))
        let legacy = ProactiveMessageIdentity(id: nil, content: "hello", date: delivery.addingTimeInterval(10))
        let earlier = ProactiveMessageIdentity(id: nil, content: "hello", date: delivery.addingTimeInterval(-86_400))

        XCTAssertTrue(first.matches(duplicate))
        XCTAssertTrue(first.matches(legacy))
        XCTAssertFalse(first.matches(separate))
        XCTAssertFalse(first.matches(earlier))
    }

    private func service(
        performRequest: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) -> ProactiveService {
        ProactiveService(
            baseURL: URL(string: "https://example.test")!,
            authorizationHeader: { "Bearer test-session" },
            performRequest: performRequest
        )
    }

    private static func response(
        _ request: URLRequest, status: Int = 200, json: String = ""
    ) throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        return (Data(json.utf8), try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }
}
