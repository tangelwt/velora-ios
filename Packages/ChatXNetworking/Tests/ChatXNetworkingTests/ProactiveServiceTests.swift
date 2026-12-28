import Foundation
import XCTest
@testable import ChatXNetworking

final class ProactiveServiceTests: XCTestCase {
    func testDeletionPinsTheConfirmedBearerAndCannotClearALaterLogin() async throws {
        let session = BackendSession.shared
        session.clearCredentials()
        defer { session.clearCredentials() }
        let installation = UUID().uuidString
        let original = UUID().uuidString
        let other = UUID().uuidString
        XCTAssertTrue(session.adoptLinkedSession(token: "original", userId: original,
            installationId: installation, expectedGeneration: session.credentialGeneration))
        let target = try XCTUnwrap(AccountDeletionTarget.current)
        let service = service { request in
            XCTAssertEqual(request.url?.path, "/v1/auth/delete")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer original")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Velora-Expected-Account"), original)
            let body = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
            XCTAssertEqual(body["user_id"], original)
            // The old deletion succeeds after a new Apple login.
            XCTAssertTrue(session.adoptLinkedSession(token: "other", userId: other,
                installationId: installation, expectedGeneration: session.credentialGeneration))
            return try Self.response(request, json: #"{"code":0}"#)
        }
        try await service.deleteAccount(target)
        XCTAssertFalse(target.clearIfCurrent())
        XCTAssertEqual(BackendAuth.sessionUserID, other)
        XCTAssertEqual(BackendAuth.authorizationHeader, "Bearer other")
        let active = try XCTUnwrap(AccountDeletionTarget.current)
        XCTAssertTrue(active.clearIfCurrent())
        XCTAssertNil(BackendAuth.authorizationHeader)
    }

    func testDeletionCannotFollowAReLoginToTheSameUserID() async throws {
        let session = BackendSession.shared
        session.clearCredentials()
        defer { session.clearCredentials() }
        let id = UUID().uuidString
        let installation = UUID().uuidString
        XCTAssertTrue(session.adoptLinkedSession(token: "before", userId: id,
            installationId: installation, expectedGeneration: session.credentialGeneration))
        let target = try XCTUnwrap(AccountDeletionTarget.current)
        XCTAssertTrue(session.adoptLinkedSession(token: "after", userId: id,
            installationId: installation, expectedGeneration: session.credentialGeneration))
        let service = service { request in
            XCTFail("An obsolete confirmation must not send a request")
            return try Self.response(request, json: #"{"code":0}"#)
        }
        do {
            try await service.deleteAccount(target)
            XCTFail("Expected a stale confirmation to fail")
        } catch BackendSessionError.accountChanged {}
        XCTAssertFalse(target.clearIfCurrent())
        XCTAssertEqual(BackendAuth.authorizationHeader, "Bearer after")
    }

    func testDeletionRequiresAPositiveReceipt() async throws {
        let session = BackendSession.shared
        session.clearCredentials()
        defer { session.clearCredentials() }
        XCTAssertTrue(session.adoptLinkedSession(token: "active", userId: UUID().uuidString,
            installationId: UUID().uuidString, expectedGeneration: session.credentialGeneration))
        let target = try XCTUnwrap(AccountDeletionTarget.current)
        let service = service { request in
            try Self.response(request, json: #"{"code":403}"#)
        }
        do {
            try await service.deleteAccount(target)
            XCTFail("Expected failure despite HTTP 200")
        } catch ProactiveError.serverError(403) {}
        XCTAssertEqual(AccountDeletionTarget.current, target)
        XCTAssertEqual(BackendAuth.authorizationHeader, "Bearer active")
    }

    func testMemoryPagesAndBoundChatUploads() async throws {
        let first = UUID().uuidString
        let second = UUID().uuidString
        let service = service { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Velora-Expected-Account"), "me")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            if request.url?.path == "/v1/chat/sync" {
                return try Self.response(request, json: #"{"code":0}"#)
            }
            XCTAssertEqual(body["paginate"] as? Bool, true)
            let next = body["cursor"] as? String
            if let next { XCTAssertEqual(next, first) }
            let id = next == nil ? first : second
            let page = next == nil ? #""has_more":true,"next_cursor":"\#(first)""# : #""has_more":false"#
            return try Self.response(request, json: """
            {"code":0,"data":{"memories":[{"id":"\(id)","companion_id":"sua","text":"hello"}],\(page)}}
            """)
        }
        let result = try await service.fetchMemories(userId: "me", companionId: "sua", expectedAccount: "me")
        XCTAssertEqual(result.map(\.id), [first, second])
        try await service.syncChatMessages(userId: "me", companionId: "sua",
                                           messages: [["id": "1", "role": "user", "content": "hi"]])
    }

    func testLargeMemoryWriteIsSplit() async throws {
        actor Recorder {
            var counts = [Int]()
            func record(_ count: Int) { counts.append(count) }
        }
        let recorder = Recorder()
        let service = service { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            let rows = try XCTUnwrap(body["memories"] as? [[String: String]])
            await recorder.record(rows.count)
            return try Self.response(request, json: #"{"code":0}"#)
        }
        let rows = (0..<401).map { ["id": String($0), "text": "hi"] }
        try await service.syncMemories(userId: "me", companionId: "sua", memories: rows, expectedAccount: "me")
        let counts = await recorder.counts
        XCTAssertEqual(counts, [200, 200, 1])
    }

    func testMultiRolePreferencesKeepPausedRolesAndInboxHistoryDistinct() async throws {
        let service = service { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Velora-Expected-Account"), "account-id")
            return try Self.response(request, json: #"{"code":0,"data":{"status":"disabled","companion_id":"legacy","companion_name":"Legacy","disabled_companion_ids":["ivy"],"eligible":true,"device_registered":true,"notifications_muted":false,"mobile_alerts_enabled":false,"enabled_companions":[{"id":"ren","name":"Ren"},{"id":"yuki","name":"Yuki"}],"inbox_companions":[{"id":"ivy","name":"Ivy","last_message_at":"2026-12-08T10:00:00.000Z"}]}}"#)
        }
        let loaded = try await service.preferences(expectedAccount: "account-id")
        let preferences = try XCTUnwrap(loaded)

        XCTAssertTrue(preferences.supportsMultipleCompanions)
        XCTAssertEqual(preferences.status, .disabled)
        XCTAssertEqual(preferences.enabledCompanions.map(\.id), ["ren", "yuki"])
        XCTAssertTrue(preferences.isEnabled(for: "ren"))
        XCTAssertTrue(preferences.isEnabled(for: "yuki"))
        XCTAssertFalse(preferences.isEnabled(for: "ivy"))
        XCTAssertEqual(preferences.inboxCompanions.first?.id, "ivy")
        XCTAssertEqual(preferences.inboxCompanions.first?.lastMessageAt, "2026-12-08T10:00:00.000Z")
        XCTAssertFalse(preferences.mobileAlertsEnabled)
    }

    func testChatSendsOnlyBoundedTextAndStableTurnAndReplyIDs() async throws {
        let turnID = UUID(uuidString: "ce8b3ce7-6cb0-496d-bcea-4c1cd8f1214b")!
        let messageID = "43c24188-a6a8-4041-998b-9d459c794b1e"
        let service = service { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Velora-Expected-Account"), "account-id")
            let body = try XCTUnwrap(request.httpBody)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["action", "companion", "timezone", "turn"])
            XCTAssertEqual(object["action"] as? String, "chat")
            XCTAssertEqual(object["timezone"] as? String, "Asia/Shanghai")
            let turn = try XCTUnwrap(object["turn"] as? [String: String])
            XCTAssertEqual(turn["id"], turnID.uuidString.lowercased())
            XCTAssertEqual(turn["reply_to_message_id"], messageID)
            XCTAssertEqual(turn["user_text"], "Let's discuss music")
            let excerpt = try XCTUnwrap(turn["assistant_text"])
            XCTAssertLessThanOrEqual(excerpt.utf8.count, 240)
            XCTAssertFalse(excerpt.contains("example.test"))
            return try Self.response(request, json: Self.legacyDisabled)
        }

        let turn = ProactiveCompletedTurn(id: turnID, userText: "Let's discuss https://example.test/image music",
                                          assistantText: "www.example.test " + String(repeating: "音", count: 800),
                                          replyToMessageID: messageID)
        let profile = ProactiveCompanion(id: "ren", name: "Ren", personality: "Warm", voiceID: "voice")
        _ = try await service.updatePreferences(.chat(profile, timezone: "Asia/Shanghai", turn: turn), expectedAccount: "account-id")
    }

    func testPhotoTurnCanOmitTextAndSettingsActionsStayIndependent() async throws {
        let profile = ProactiveCompanion(id: "ren", name: "Ren", personality: "Warm", voiceID: "voice")
        let turn = ProactiveCompletedTurn(id: UUID(), userText: nil, assistantText: "data:image/png;base64,ABCD")
        let actions: [(ProactivePreferenceAction, String)] = [
            (.chat(profile, timezone: "UTC", turn: turn), "chat"), (.resume, "resume"),
            (.setMobileAlerts(false), "set_mobile_alerts")
        ]
        for (action, actionName) in actions {
            let service = service { request in
                let body = try XCTUnwrap(request.httpBody)
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(object["action"] as? String, actionName)
                switch actionName {
                case "chat": XCTAssertEqual((object["turn"] as? [String: String])?.keys.sorted(), ["id"])
                case "resume": XCTAssertEqual(Set(object.keys), ["action"])
                default: XCTAssertEqual(object["enabled"] as? Bool, false)
                }
                return try Self.response(request, json: Self.legacyDisabled)
            }
            _ = try await service.updatePreferences(action)
        }
    }

    func testOptOutKeepsOnlyReceiptIdentifiers() async throws {
        let id = UUID()
        let replyID = UUID().uuidString.lowercased()
        let completedAt = Date(timeIntervalSince1970: 1_797_000_000)
        let turn = ProactiveCompletedTurn(id: id, userText: "private", assistantText: "also private", replyToMessageID: replyID)
        let service = service { request in
            let body = try XCTUnwrap(request.httpBody)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let receipt = try XCTUnwrap(object["turn"] as? [String: Any])
            XCTAssertEqual(Set(receipt.keys), ["id", "reply_to_message_id", "receipt_only", "completed_at"])
            XCTAssertEqual(receipt["id"] as? String, id.uuidString.lowercased())
            XCTAssertEqual(receipt["reply_to_message_id"] as? String, replyID)
            XCTAssertEqual(receipt["receipt_only"] as? Bool, true)
            let timestamp = try XCTUnwrap(receipt["completed_at"] as? String)
            XCTAssertEqual(try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp), completedAt)
            return try Self.response(request, json: Self.legacyDisabled)
        }
        let profile = ProactiveCompanion(id: "ren", name: "Ren", personality: "Warm", voiceID: "voice")
        _ = try await service.updatePreferences(.chat(profile, timezone: "UTC", turn: turn.withoutExcerpts(receiptOnly: true).withCompletedAt(completedAt)))
    }

    private static let legacyDisabled = #"{"code":0,"data":{"status":"disabled","companion_id":null,"companion_name":null,"disabled_companion_ids":["ren"],"eligible":true,"device_registered":false,"notifications_muted":false}}"#

    func testAuthenticatedPreferencesPreserveAccountOptOutRegardlessOfEligibility() async throws {
        let service = service { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v2/proactive/preferences")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
            return try Self.response(request, json: #"{"code":0,"data":{"status":"disabled","companion_id":null,"companion_name":null,"disabled_companion_ids":["ren"],"eligible":true,"device_registered":false,"notifications_muted":true}}"#)
        }

        let result = try await service.preferences()

        XCTAssertEqual(result?.status, .disabled)
        XCTAssertEqual(result?.supportsMultipleCompanions, false)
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
        XCTAssertTrue(result.isEnabled(for: "ren"))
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

    func testPushAndFetchedMessagesShareCanonicalIDAndIgnoreLegacyPhoto() async throws {
        let service = service { request in
            XCTAssertEqual(request.url?.path, "/v1/proactive/messages")
            return try Self.response(request, json: #"{"code":0,"data":{"messages":[{"id":"0B305F8E-A7AA-48A2-A713-7448D3690A73","content":"hello","media_type":"photo","sent_at":"2026-12-08T12:07:00.123Z","image_url":"https://example.test/image"},{"id":"42","content":"hi again","sent_at":"2026-12-08T12:08:00.123Z"}]}}"#)
        }
        let result = try await service.fetchProactiveMessages(userId: "user", companionId: "ren")
        let fetched = try XCTUnwrap(result.first)
        let push = try XCTUnwrap(ProactivePushPayload([
            "velora": ["message_id": fetched.id.lowercased(), "companion_id": "ren", "user_id": "account-id"]
        ]))

        XCTAssertEqual(fetched.canonicalID, push.messageID)
        XCTAssertEqual(result.map(\.content), ["hello", "hi again"])
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(fetched)) as? [String: Any])
        XCTAssertNil(encoded["image_url"])
        XCTAssertNil(encoded["media_type"])
        XCTAssertEqual(push.companionID, "ren")
        XCTAssertNil(push.content)
        XCTAssertEqual(push.recipientID, "account-id")
        let legacy = ProactivePushPayload([
            "velora": ["companion_id": "ren", "message": "hello", "image_url": "https://example.test/image"]
        ])
        XCTAssertEqual(legacy?.content, "hello")
        XCTAssertNil(legacy?.messageID)
        XCTAssertNil(ProactivePushPayload(["velora": ["companion_id": "ren"]]))
    }

    func testStoryMetadataIsOptionalAndDoesNotChangeMessageIdentity() async throws {
        let service = service { request in
            try Self.response(request, json: #"{"code":0,"data":{"messages":[{"id":"MESSAGE-A","content":"The piano stayed open tonight.","sent_at":"2026-12-08T12:07:00.123Z","story_id":"vivienne_217","story_event":"public_encore"},{"id":"MESSAGE-B","content":"How was your day?","sent_at":"2026-12-08T12:08:00.123Z"}]}}"#)
        }
        let messages = try await service.fetchProactiveMessages(userId: "test", companionId: "vivienne")
        XCTAssertEqual(messages.map(\.canonicalID), ["message-a", "message-b"])
        XCTAssertEqual(messages.first?.story_id, "vivienne_217")
        XCTAssertEqual(messages.first?.story_event, "public_encore")
        XCTAssertNil(messages.last?.story_id)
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
