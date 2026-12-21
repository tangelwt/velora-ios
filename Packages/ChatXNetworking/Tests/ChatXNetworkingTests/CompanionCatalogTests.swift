import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import ChatXNetworking

final class CompanionCatalogTests: XCTestCase {
    func testBinaryWebPRepairedAfter304AndAvailableOffline() async throws {
        let fixture = CatalogFixture(roles: [.init(id: "vivienne", avatar: "a")])
        let setup = try CatalogSetup(fixture: fixture)
        defer { setup.cleanUp() }
        let hash = CatalogFixture.hash("a")
        let webP = try XCTUnwrap(Data(base64Encoded: "UklGRjYAAABXRUJQVlA4ICoAAABwAQCdASoCAAIAAgA0JaACdAFAAAD++sQ//0JP/+Js//pNnwiowmkjsAA="))
        await fixture.setBinary(Data("<html>unavailable</html>".utf8))
        try await setup.store.synchronize(using: setup.client) { _ in }
        XCTAssertNil(setup.store.avatarFile(hash: hash))
        XCTAssertFalse(CompanionCatalogClient.acceptsImage(webP.dropLast(), mimeType: "application/octet-stream"))
        XCTAssertFalse(CompanionCatalogClient.acceptsImage(webP, mimeType: "text/html"))
        await fixture.setBinary(webP)
        let updates = CatalogUpdates()
        try await setup.store.synchronize(using: setup.client) { await updates.add($0) }
        let published = await updates.available
        XCTAssertEqual(published, [hash])
        let file = try XCTUnwrap(setup.store.cachedSnapshot()?.avatarFiles[hash])
        XCTAssertEqual(try Data(contentsOf: file), webP)
        try await setup.store.synchronize(using: setup.client) { _ in }
        let requests = await fixture.avatarRequests
        XCTAssertEqual(requests, 2)
    }

    func testColdStartOrdersFirstTwentyAnd304DoesNotRedownload() async throws {
        let fixture = CatalogFixture(roles: (0..<23).map { .init(id: "r\($0)") })
        let setup = try CatalogSetup(fixture: fixture)
        defer { setup.cleanUp() }
        let updates = CatalogUpdates()
        try await setup.store.synchronize(using: setup.client) { await updates.add($0) }

        let batches = await fixture.roleRequests
        let expected = (0..<23).map { "r\($0)" }
        XCTAssertEqual(batches, [Array(expected.prefix(20)), Array(expected.dropFirst(20))])
        let counts = await updates.counts
        XCTAssertEqual(counts.first(where: { $0 > 0 }), 20)
        XCTAssertEqual(setup.store.cachedSnapshot()?.roles.map(\.companion.id), expected)

        try await setup.store.synchronize(using: setup.client) { _ in }
        let unchangedBatches = await fixture.roleRequests
        let etags = await fixture.receivedETags
        XCTAssertEqual(unchangedBatches, batches)
        XCTAssertEqual(etags, [nil, "\"v1\""])
    }

    func testDeltaUpdatesAnAvatarDeletesOneRoleAndLeavesHistoryAlone() async throws {
        let fixture = CatalogFixture(roles: [
            .init(id: "kept"),
            .init(id: "changed", avatar: "a"),
            .init(id: "deleted", avatar: "b")
        ])
        let setup = try CatalogSetup(fixture: fixture)
        defer { setup.cleanUp() }
        let history = setup.directory.appendingPathComponent("existing-conversation")
        try Data("existing transcript".utf8).write(to: history)
        try await setup.store.synchronize(using: setup.client) { _ in }
        XCTAssertNotNil(setup.store.avatarFile(hash: CatalogFixture.hash("a")))
        XCTAssertNotNil(setup.store.avatarFile(hash: CatalogFixture.hash("b")))

        await fixture.set(roles: [
            .init(id: "new"),
            .init(id: "kept"),
            .init(id: "changed", version: "2", avatar: "c"),
            .init(id: "deleted", version: "2", deleted: true)
        ], etag: "\"v2\"")
        try await setup.store.synchronize(using: setup.client) { _ in }

        let batches = await fixture.roleRequests
        XCTAssertEqual(batches.last, ["new", "changed"])
        XCTAssertEqual(setup.store.cachedSnapshot()?.roles.map(\.companion.id), ["new", "kept", "changed"])
        XCTAssertNil(setup.store.avatarFile(hash: CatalogFixture.hash("a")))
        XCTAssertNil(setup.store.avatarFile(hash: CatalogFixture.hash("b")))
        XCTAssertNotNil(setup.store.avatarFile(hash: CatalogFixture.hash("c")))
        XCTAssertEqual(try String(contentsOf: history, encoding: .utf8), "existing transcript")
    }

    func testInvalidReplacementLeavesOldVersionUntil304RetrySucceeds() async throws {
        let fixture = CatalogFixture(roles: [.init(id: "changed", avatar: "a")])
        let setup = try CatalogSetup(fixture: fixture)
        defer { setup.cleanUp() }
        try await setup.store.synchronize(using: setup.client) { _ in }

        await fixture.set(roles: [.init(id: "changed", version: "2", avatar: "b")], etag: "\"v2\"")
        await fixture.setFailedAvatar("b")
        try await setup.store.synchronize(using: setup.client) { _ in }
        XCTAssertEqual(setup.store.cachedSnapshot()?.roles.first?.version, "1")
        XCTAssertNotNil(setup.store.avatarFile(hash: CatalogFixture.hash("a")))
        XCTAssertNil(setup.store.avatarFile(hash: CatalogFixture.hash("b")))

        await fixture.setFailedAvatar(nil)
        try await setup.store.synchronize(using: setup.client) { _ in }
        XCTAssertEqual(setup.store.cachedSnapshot()?.roles.first?.version, "2")
        XCTAssertNil(setup.store.avatarFile(hash: CatalogFixture.hash("a")))
        XCTAssertNotNil(setup.store.avatarFile(hash: CatalogFixture.hash("b")))
    }

    func testMalformedManifestNeverMutatesLastGoodSnapshot() async throws {
        let fixture = CatalogFixture(roles: [.init(id: "same")])
        let setup = try CatalogSetup(fixture: fixture)
        defer { setup.cleanUp() }
        try await setup.store.synchronize(using: setup.client) { _ in }
        await fixture.set(roles: [.init(id: "same"), .init(id: "same", deleted: true)], etag: "\"v2\"")
        do {
            try await setup.store.synchronize(using: setup.client) { _ in }
            XCTFail("Duplicate IDs should invalidate the entire manifest")
        } catch let error as CompanionCatalogError {
            XCTAssertEqual(error, .invalidResponse)
        }
        XCTAssertEqual(setup.store.cachedSnapshot()?.roles.map(\.companion.id), ["same"])
    }

    func testRestartOfflineRetainsRolesAndSharedAvatar() async throws {
        let fixture = CatalogFixture(roles: [
            .init(id: "remove", avatar: "a"),
            .init(id: "keep", avatar: "a")
        ])
        let setup = try CatalogSetup(fixture: fixture)
        defer { setup.cleanUp() }
        try await setup.store.synchronize(using: setup.client) { _ in }

        await fixture.set(roles: [.init(id: "keep", avatar: "a")], etag: "\"v2\"")
        try await setup.store.synchronize(using: setup.client) { _ in }
        await fixture.setOffline()
        let reopened = CompanionCatalogStore(directory: setup.directory.appendingPathComponent("catalog")) {
            CatalogFixture.hash(String(decoding: $0, as: UTF8.self))
        }
        do {
            try await reopened.synchronize(using: setup.client) { _ in }
            XCTFail("The offline request should fail")
        } catch is URLError {}
        XCTAssertEqual(reopened.cachedSnapshot()?.roles.map(\.companion.id), ["keep"])
        XCTAssertNotNil(reopened.avatarFile(hash: CatalogFixture.hash("a")))
    }
}

private actor CatalogUpdates {
    private(set) var counts: [Int] = []
    private(set) var available: Set<String> = []
    func add(_ snapshot: CompanionCatalogSnapshot) {
        counts.append(snapshot.roles.count)
        available.formUnion(snapshot.avatarFiles.keys)
    }
}

private struct CatalogSetup {
    let directory: URL
    let store: CompanionCatalogStore
    let client: CompanionCatalogClient

    init(fixture: CatalogFixture) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = CompanionCatalogStore(directory: directory.appendingPathComponent("catalog")) { data in
            CatalogFixture.hash(data.starts(with: "RIFF".utf8) ? "a" : String(decoding: data, as: UTF8.self))
        }
        client = CompanionCatalogClient(baseURL: URL(string: "https://example.test")!) {
            try await fixture.respond(to: $0)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
}

private actor CatalogFixture {
    struct Role: Sendable {
        let id: String
        var version = "1"
        var avatar: String? = nil
        var deleted = false

        var entry: [String: Any] {
            [
                "id": id, "version": version, "deleted": deleted,
                "avatar_sha256": avatar.map(CatalogFixture.hash) as Any? ?? NSNull()
            ]
        }

        var detail: [String: Any] {
            [
                "version": version,
                "avatar_sha256": avatar.map(CatalogFixture.hash) as Any? ?? NSNull(),
                "companion": [
                    "id": id, "name": id, "age": 24, "subtitle": "", "tags": [],
                    "relationship_style": "", "prompt_profile": "", "room_scene": "", "voice_id": "",
                    "avatar_url": avatar.map { "https://example.test/avatar/\($0)" } ?? "",
                    "creator_id": "", "creator_display_name": "", "status": "published",
                    "is_official": false, "is_user_created": true, "like_count": 0, "usage_count": 0, "report_count": 0
                ] as [String: Any]
            ]
        }
    }

    private var roles: [Role]
    private var etag = "\"v1\""
    private var binary: Data?
    private(set) var avatarRequests = 0
    func setBinary(_ data: Data) { binary = data }
    private var failedAvatar: String?
    private var offline = false
    private(set) var roleRequests: [[String]] = []
    private(set) var receivedETags: [String?] = []

    init(roles: [Role]) { self.roles = roles }

    func set(roles: [Role], etag: String) {
        self.roles = roles
        self.etag = etag
    }

    func setFailedAvatar(_ value: String?) { failedAvatar = value }
    func setOffline() { offline = true }

    nonisolated static func hash(_ value: String) -> String { String(repeating: value, count: 64) }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        let url = try XCTUnwrap(request.url)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        if url.path.hasPrefix("/avatar/") {
            avatarRequests += 1
            if let binary {
                return (binary, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                               headerFields: ["Content-Type": "application/octet-stream"])!)
            }
            let byte = url.lastPathComponent
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!
            return (Data((failedAvatar == byte ? "f" : byte).utf8), response)
        }
        if url.path.hasSuffix("/catalog/roles") {
            let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.compactMap(\.value) ?? []
            roleRequests.append(ids)
            let active = roles.filter { ids.contains($0.id) && !$0.deleted }
            return try json(url, "roles", active.map(\.detail))
        }
        let sent = request.value(forHTTPHeaderField: "If-None-Match")
        receivedETags.append(sent)
        if sent == etag {
            return (Data(), HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: nil)!)
        }
        return try json(url, "items", roles.map(\.entry), headers: ["ETag": etag])
    }

    private func json(_ url: URL, _ key: String, _ value: [[String: Any]], headers: [String: String]? = nil) throws -> (Data, URLResponse) {
        let body = try JSONSerialization.data(withJSONObject: ["code": 0, "data": [key: value]])
        return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!)
    }
}
