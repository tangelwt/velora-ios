import XCTest
import Foundation
@testable import ChatXNetworking

final class CompanionMemorySyncTests: XCTestCase {
    private func service(json: String, check: @escaping @Sendable (URLRequest) throws -> Void = { _ in }) -> ProactiveService {
        ProactiveService(baseURL: URL(string: "https://example.invalid")!, authorizationHeader: { "Bearer fixture" }) { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Velora-Expected-Account"), "test-account")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            try check(request)
            return (Data(json.utf8), try XCTUnwrap(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    func testEditsAndDeletesPreserveRoleAndStableID() async throws {
        let id = UUID().uuidString
        let record = ["id": id, "text": "[Shared choice] Plans → Stay", "source": "user"]
        let api = service(json: #"{"code":0}"#) { request in
            let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["companion_id"] as? String, "one")
            XCTAssertEqual(body["user_id"] as? String, "device")
            switch request.url?.path {
            case "/v1/memories/sync": XCTAssertEqual(body["memories"] as? [[String: String]], [record])
            case "/v1/memories/delete":
                XCTAssertEqual(body["memory_id"] as? String, id)
                XCTAssertNil(body["text"])
            default: XCTFail("Unexpected route")
            }
        }
        try await api.syncMemories(userId: "device", companionId: "one", memories: [record], expectedAccount: "test-account")
        try await api.deleteMemory(userId: "device", companionId: "one", memoryId: id, expectedAccount: "test-account")
    }

    func testFailedReceiptsAreNotSuccessEvenWithHTTP200() async throws {
        let api = service(json: #"{"code":500}"#)
        do {
            try await api.deleteMemory(userId: "device", companionId: "one", memoryId: "x", expectedAccount: "test-account")
            XCTFail("Ignored deletion failure")
        } catch ProactiveError.serverError(500) {}
        do {
            // Empty snapshots intentionally send no batches. Exercise a real
            // batch so the failed receipt is actually delivered and checked.
            let row = ["id": UUID().uuidString, "text": "A shared choice", "source": "user"]
            try await api.syncMemories(userId: "device", companionId: "one", memories: [row], expectedAccount: "test-account")
            XCTFail("Ignored sync failure")
        } catch ProactiveError.serverError(500) {}
        do {
            try await api.registerDevice(userId: "device", apnsToken: "fixture", timezone: "UTC", tier: "pro", expectedAccount: "test-account")
            XCTFail("Cached failed registration")
        } catch ProactiveError.serverError(500) {}
        do {
            _ = try await api.fetchProactiveMessages(userId: "device", companionId: "one", expectedAccount: "test-account")
            XCTFail("Reported a failure as an empty inbox")
        } catch ProactiveError.serverError(500) {}
    }

    func testEmptyMemoryBatchDoesNotPost() async throws {
        let api = service(json: #"{"code":500}"#) { _ in
            XCTFail("An empty batch should not upload")
        }
        try await api.syncMemories(userId: "device", companionId: "one", memories: [], expectedAccount: "test-account")
    }

    func testInvalidOrForeignSnapshotCannotEraseLocalData() async throws {
        let record = #"{"id":"1c3294be-338b-4885-9bc3-28069673ad17","companion_id":"two","text":"Test"}"#
        for json in [#"{"code":0}"#, #"{"code":503,"data":{"memories":[]}}"#,
                     #"{"code":0,"data":{"memories":[\#(record)]}}"#,
                     #"{"code":0,"data":{"memories":[],"has_more":true}}"#] {
            do {
                _ = try await service(json: json).fetchMemories(userId: "device", companionId: "one", expectedAccount: "test-account")
                XCTFail("Expected snapshot rejection")
            } catch ProactiveError.serverError {}
        }
        let api = service(json: #"{"code":0,"data":{"memories":[\#(record)]}}"#)
        let items = try await api.fetchMemories(userId: "device", companionId: "two", expectedAccount: "test-account")
        XCTAssertEqual(items.map(\.text), ["Test"])
    }

    func testUnauthenticatedMutationNeverLeavesDevice() async throws {
        let api = ProactiveService(baseURL: URL(string: "https://example.invalid")!, authorizationHeader: { nil }) { _ in
            XCTFail("Unexpected request")
            throw URLError(.badURL)
        }
        do {
            try await api.deleteMemory(userId: "device", companionId: "one", memoryId: "id", expectedAccount: "test-account")
            XCTFail("Signed out")
        } catch ProactiveError.serverError(401) {}
    }

    func testEnrollmentAndPhoneAlertsAreIndependent() async throws {
        for eligible in [false, true] {
            for paused in [false, true] {
                for alerts in [false, true] {
                    let status = paused ? "disabled" : "unconfigured"
                    let json = #"{"code":0,"data":{"status":"\#(status)","disabled_companion_ids":["off"],"eligible":\#(eligible),"device_registered":false,"notifications_muted":false,"mobile_alerts_enabled":\#(alerts),"enabled_companions":[{"id":"a"},{"id":"b"}]}}"#
                    let result = try await service(json: json).preferences(expectedAccount: "test-account")
                    let preferences = try XCTUnwrap(result)
                    for id in ["a", "b", "new"] {
                        XCTAssertEqual(preferences.acceptsCompletedTurn(for: id, legacyOptOut: false), eligible && !paused)
                        XCTAssertFalse(preferences.acceptsCompletedTurn(for: id, legacyOptOut: true))
                        XCTAssertEqual(preferences.canOfferMobileAlerts(for: id), eligible && !paused && !alerts && id != "new")
                    }
                    XCTAssertFalse(preferences.acceptsCompletedTurn(for: "off", legacyOptOut: false))
                }
            }
        }
    }
}

extension CompanionMemorySyncTests {
    func testOnlyExplicitFinalPageCanConfirmAbsence() async throws {
        let old = try await service(json: #"{"code":0,"data":{"memories":[]}}"#)
            .fetchMemorySnapshot(userId:"test-account", companionId:"one", expectedAccount:"test-account")
        XCTAssertFalse(old.complete)
        let final = try await service(json: #"{"code":0,"data":{"memories":[],"has_more":false}}"#)
            .fetchMemorySnapshot(userId:"test-account", companionId:"one", expectedAccount:"test-account")
        XCTAssertTrue(final.complete)
    }
}
