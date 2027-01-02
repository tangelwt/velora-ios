import CryptoKit
import Foundation
import XCTest
@testable import ChatXCore
@testable import ChatXNetworking

/// Local simulated gateway responses for the remote-episode client:
/// credential handling, trusted asset origins, integrity, unpublish
/// purging, offline cache lifetime and pagination.
final class SpaceEpisodeServiceTests: XCTestCase {

    private final class Stub: @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        var handler: (URLRequest) throws -> (Data, URLResponse) = { _ in
            throw URLError(.notConnectedToInternet)
        }
        var requests: [URLRequest] { lock.withLock { _requests } }
        func reset() { lock.withLock { _requests = [] } }
        func transport(_ request: URLRequest) async throws -> (Data, URLResponse) {
            lock.withLock { _requests.append(request) }
            return try handler(request)
        }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var _now = Date(timeIntervalSince1970: 1_700_000_000)
        var now: Date {
            get { lock.withLock { _now } }
            set { lock.withLock { _now = newValue } }
        }
    }

    private let base = URL(string: "https://www.velora.black")!
    private let payload = Data("scene-image-bytes".utf8)

    private func response(_ request: URLRequest, status: Int = 200,
                          body: Data = Data(), url: URL? = nil) -> (Data, URLResponse) {
        (body, HTTPURLResponse(url: url ?? request.url!, statusCode: status,
                               httpVersion: nil, headerFields: nil)!)
    }

    private func episodeJSON(assetURL: String = "/media/bg.jpg",
                             declareSHA: Bool = true,
                             declareBytes: Bool = true) -> Data {
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let shaField = declareSHA ? ",\"sha256\":\"\(sha)\"" : ""
        let bytesField = declareBytes ? ",\"bytes\":\(payload.count)" : ""
        let json = """
        {"code":0,"data":{
          "schema":"velora.space.episode/v1","episodeId":"sua-rain-01","role":"sua",
          "version":1,"status":"published","title":{"en":"One Umbrella"},
          "invitation":{"en":"Come in"},"entryNodeId":"arrival",
          "nodes":[
            {"id":"arrival","stage":"opening","lines":[{"text":{"en":"You came."}}],
             "backgroundAssetId":"bg",
             "options":[{"id":"a1","text":{"en":"Stay"},"next":"finale","memory":""}]},
            {"id":"finale","stage":"ending","lines":[{"text":{"en":"Tomorrow."}}],
             "options":[]}],
          "assets":[{"id":"bg","kind":"image","fileName":"bg.jpg"\(bytesField)\(shaField),"url":"\(assetURL)"}]}}
        """
        return Data(json.utf8)
    }

    private func summaryJSON(_ index: Int) -> String {
        """
        {"schema":"velora.space.episode/v1","episodeId":"ep-\(index)","role":"sua",
         "version":1,"status":"published","title":{"en":"Episode \(index)"},
         "invitation":{"en":"Come"},"entryNodeId":"arrival"}
        """
    }

    private func listJSON(indices: [Int], cursor: String?) -> Data {
        let cursorField = cursor.map { "\"nextCursor\":\"\($0)\"" } ?? "\"nextCursor\":null"
        return Data("""
        {"code":0,"data":{"items":[\(indices.map(summaryJSON).joined(separator: ","))],
        \(cursorField)}}
        """.utf8)
    }

    private func makeService(stub: Stub, clock: Clock = Clock()) throws
        -> (SpaceEpisodeService, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("space-episode-tests-\(UUID().uuidString)", isDirectory: true)
        let service = SpaceEpisodeService(
            baseURL: base, cacheRoot: root,
            authorizationHeader: { "Bearer test-session" },
            transport: { try await stub.transport($0) },
            now: { clock.now })
        return (service, root)
    }

    // MARK: - Credentials and trusted origins

    func testAssetDownloadCarriesNoBearerButCatalogueDoes() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            if request.url?.path == "/v1/space-episodes" {
                return response(request, body: listJSON(indices: [1], cursor: nil))
            }
            if request.url?.path.contains("/assets/") == true
                || request.url?.path == "/media/bg.jpg" {
                return response(request, body: payload)
            }
            return response(request, body: episodeJSON())
        }
        _ = try await service.episodes(role: .sua)
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertEqual(try Data(contentsOf: file), payload)
        for request in stub.requests {
            let path = request.url?.path ?? ""
            if path == "/media/bg.jpg" || path.contains("/assets/") {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"),
                             "public asset download must not carry the session")
            } else {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                               "Bearer test-session")
            }
        }
    }

    func testExternalAssetURLNeverFetched() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            if request.url?.path.contains("/assets/") == true {
                return response(request, body: payload)
            }
            return response(request, body: episodeJSON(assetURL: "https://evil.example/bg.jpg"))
        }
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        _ = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertTrue(stub.requests.allSatisfy { $0.url?.host == "www.velora.black" })
    }

    func testRedirectToUntrustedHostDiscarded() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            if request.url?.path == "/media/bg.jpg" {
                // Session followed a redirect off the gateway.
                return response(request, body: payload,
                                url: URL(string: "https://evil.example/bg.jpg")!)
            }
            if request.url?.path.contains("/assets/") == true {
                return response(request, body: payload)
            }
            return response(request, body: episodeJSON())
        }
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        // First candidate discarded for leaving the origin; the
        // canonical gateway endpoint then serves the verified file.
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }

    func testCorruptCachedSceneRemovedBeforePlayerReadsItsPath() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            if request.url?.path == "/v1/space-episodes/sua-rain-01" {
                return response(request, body: episodeJSON())
            }
            return response(request, body: payload)
        }
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        try Data("damaged".utf8).write(to: file)
        let cached = await service.cachedAssetURL(episode: episode, asset: asset)
        XCTAssertNil(cached)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let repaired = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertEqual(try Data(contentsOf: repaired), payload)
    }

    func testIntegrityFailureRejectsAndLeavesNoFile() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            if request.url?.path == "/v1/space-episodes/sua-rain-01" {
                return response(request, body: episodeJSON())
            }
            return response(request, body: Data("tampered-bytes!!".utf8))
        }
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        do {
            _ = try await service.downloadAsset(episode: episode, asset: asset)
            XCTFail("tampered asset must not be used")
        } catch SpaceEpisodeServiceError.assetVerificationFailed(_) {
            // No unverified fallback to the original URL: it throws.
        }
        let cached = await service.cachedAssetURL(episode: episode, asset: asset)
        XCTAssertNil(cached)
    }

    // MARK: - Unpublish and offline cache

    func testUnpublishedDetailPurgesDetailIndexAndAssets() async throws {
        let stub = Stub()
        let (service, root) = try makeService(stub: stub)
        stub.handler = { [self] request in
            switch request.url?.path {
            case "/v1/space-episodes":
                return response(request, body: listJSON(indices: [1], cursor: nil))
            case "/media/bg.jpg":
                return response(request, body: payload)
            default:
                return response(request, body: episodeJSON())
            }
        }
        _ = try await service.episodes(role: .sua)
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // Episode unpublished: detail now 404s.
        stub.handler = { [self] request in response(request, status: 404) }
        do {
            _ = try await service.episode(id: "sua-rain-01", version: 1)
            XCTFail("unpublished episode must not come back from cache")
        } catch SpaceEpisodeServiceError.unpublished(let status) {
            XCTAssertEqual(status, 404)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path),
                       "downloaded assets purged")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(names.allSatisfy { !$0.hasPrefix("list-") && !$0.hasPrefix("episode-") },
                      "detail and index caches purged: \(names)")

        // Reopening offline cannot resurrect it either.
        stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await service.episodes(role: .sua)
            XCTFail("purged index must not serve offline")
        } catch is URLError {}
    }

    func testOfflineServesFreshCacheButNotExpiredOrServerError() async throws {
        let stub = Stub()
        let clock = Clock()
        let (service, _) = try makeService(stub: stub, clock: clock)
        stub.handler = { [self] request in
            response(request, body: listJSON(indices: [1, 2], cursor: nil))
        }
        let online = try await service.episodes(role: .sua)
        XCTAssertEqual(online.summaries.count, 2)

        // Airplane mode within the lifetime: cache stands in.
        stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        clock.now = clock.now.addingTimeInterval(24 * 60 * 60)
        let offline = try await service.episodes(role: .sua)
        XCTAssertEqual(offline.summaries.count, 2)

        // A live 500 is a server answer, not offline: no cache.
        stub.handler = { [self] request in response(request, status: 500) }
        do {
            _ = try await service.episodes(role: .sua)
            XCTFail("500 must not serve cache")
        } catch SpaceEpisodeServiceError.server(let status) {
            XCTAssertEqual(status, 500)
        }

        // Past the lifetime, offline is an error and cache is dropped.
        clock.now = clock.now.addingTimeInterval(
            SpaceEpisodeService.offlineCacheLifetime + 60)
        stub.handler = { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await service.episodes(role: .sua)
            XCTFail("expired cache must not serve offline")
        } catch is URLError {}
    }

    func testGoneListPurgesIndex() async throws {
        let stub = Stub()
        let (service, root) = try makeService(stub: stub)
        stub.handler = { [self] request in
            response(request, body: listJSON(indices: [1], cursor: nil))
        }
        _ = try await service.episodes(role: .sua)
        stub.handler = { [self] request in response(request, status: 410) }
        do {
            _ = try await service.episodes(role: .sua)
            XCTFail("410 must throw")
        } catch SpaceEpisodeServiceError.unpublished(let status) {
            XCTAssertEqual(status, 410)
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(names.allSatisfy { !$0.hasPrefix("list-") })
    }

    // MARK: - Pagination

    func testAllEpisodesReachesEleventh() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            if cursor == nil {
                return response(request, body: listJSON(indices: Array(1...10), cursor: "p2"))
            }
            return response(request, body: listJSON(indices: [11], cursor: nil))
        }
        let all = try await service.allEpisodes(role: .sua, pageSize: 10)
        XCTAssertEqual(all.count, 11)
        XCTAssertEqual(all.last?.episodeId, "ep-11")
    }

    // MARK: - Integrity declaration, unpublish purges, asset deadline

    func testAssetWithoutDeclaredSHA256RefusedBeforeFetch() async throws {
        let stub = Stub()
        let (service, _) = try makeService(stub: stub)
        stub.handler = { [self] request in
            if request.url?.path == "/v1/space-episodes/sua-rain-01" {
                return response(request, body: episodeJSON(declareSHA: false))
            }
            return response(request, body: payload)
        }
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        stub.reset()
        do {
            _ = try await service.downloadAsset(episode: episode, asset: asset)
            XCTFail("undeclared sha256 must refuse the bytes")
        } catch SpaceEpisodeServiceError.assetVerificationFailed(_) {}
        XCTAssertTrue(stub.requests.isEmpty,
                      "refused before any asset fetch")
        let cached = await service.cachedAssetURL(episode: episode, asset: asset)
        XCTAssertNil(cached)
    }

    func testListUnpublishedPurgesDetailAndAssetsToo() async throws {
        let stub = Stub()
        let (service, root) = try makeService(stub: stub)
        stub.handler = { [self] request in
            switch request.url?.path {
            case "/v1/space-episodes":
                return response(request, body: listJSON(indices: [1], cursor: nil))
            case "/media/bg.jpg":
                return response(request, body: payload)
            default:
                return response(request, body: episodeJSON())
            }
        }
        _ = try await service.episodes(role: .sua)
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // The list itself now 404s: detail and assets go with it.
        stub.handler = { [self] request in response(request, status: 404) }
        do {
            _ = try await service.episodes(role: .sua)
            XCTFail("404 list must throw")
        } catch SpaceEpisodeServiceError.unpublished(let status) {
            XCTAssertEqual(status, 404)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path),
                       "downloaded assets purged with the index")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(names.allSatisfy {
            !$0.hasPrefix("list-") && !$0.hasPrefix("episode-") && $0 != "assets"
        }, "index, detail and assets purged: \(names)")
    }

    func testAssetUnpublishedPurgesEpisodeCache() async throws {
        let stub = Stub()
        let (service, root) = try makeService(stub: stub)
        stub.handler = { [self] request in
            switch request.url?.path {
            case "/v1/space-episodes":
                return response(request, body: listJSON(indices: [1], cursor: nil))
            case "/media/bg.jpg":
                return response(request, body: payload)
            default:
                return response(request, body: episodeJSON())
            }
        }
        _ = try await service.episodes(role: .sua)
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        // Force a re-download: remove the verified file, then every
        // asset candidate answers 410.
        try FileManager.default.removeItem(at: file)
        stub.handler = { [self] request in response(request, status: 410) }
        do {
            _ = try await service.downloadAsset(episode: episode, asset: asset)
            XCTFail("gone asset must throw unpublished")
        } catch SpaceEpisodeServiceError.unpublished(let status) {
            XCTAssertEqual(status, 410)
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(names.allSatisfy {
            !$0.hasPrefix("list-") && !$0.hasPrefix("episode-")
        }, "detail and index purged by asset 410: \(names)")
        let assetsDir = root.appendingPathComponent("assets/sua-rain-01/v1")
        XCTAssertFalse(FileManager.default.fileExists(atPath: assetsDir.path),
                       "episode assets purged by asset 410")
    }

    func testDownloadedAssetExpiresWithOfflineDeadline() async throws {
        let stub = Stub()
        let clock = Clock()
        let (service, _) = try makeService(stub: stub, clock: clock)
        stub.handler = { [self] request in
            if request.url?.path == "/v1/space-episodes/sua-rain-01" {
                return response(request, body: episodeJSON())
            }
            return response(request, body: payload)
        }
        let episode = try await service.episode(id: "sua-rain-01", version: 1)
        let asset = try XCTUnwrap(episode.asset("bg"))
        let file = try await service.downloadAsset(episode: episode, asset: asset)
        var cached = await service.cachedAssetURL(episode: episode, asset: asset)
        XCTAssertEqual(cached, file)

        // Past the offline deadline the downloaded asset is deleted,
        // not served, and entry pruning removes it by path too.
        clock.now = clock.now.addingTimeInterval(
            SpaceEpisodeService.offlineCacheLifetime + 60)
        await service.pruneExpiredAsset(episode: episode, asset: asset)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path),
                       "expired asset pruned before referencing")
        cached = await service.cachedAssetURL(episode: episode, asset: asset)
        XCTAssertNil(cached)

        // Re-download online stamps it fresh again.
        let again = try await service.downloadAsset(episode: episode, asset: asset)
        cached = await service.cachedAssetURL(episode: episode, asset: asset)
        XCTAssertEqual(cached, again)
    }

    private func plansFixture(locked: Bool = false, extraMedia: Bool = false) async throws
        -> (SpaceEpisodeService, Stub, Clock, SpaceEpisodeSummary, URL) {
        let stub = Stub()
        let clock = Clock()
        let (service, root) = try makeService(stub: stub, clock: clock)
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let access = locked ? """
        ,"spaceAccess":{"proOnly":true},"previewAsset":{"id":"bg","kind":"image","bytes":\(payload.count),"sha256":"\(sha)"}
        """ : ""
        let summary = summaryJSON(1).replacingOccurrences(of: "ep-1", with: "sua-rain-01")
        let list = Data("""
        {"code":0,"data":{"items":[\(summary.dropLast())\(access)}],"nextCursor":null}}
        """.utf8)
        stub.handler = { [self] request in
            if request.url?.path == "/v1/space-episodes" { return response(request, body: list) }
            if extraMedia {
                let assets = """
                {"id":"voice","kind":"voice","bytes":\(payload.count),"sha256":"\(sha)"},
                {"id":"other","kind":"image","bytes":\(payload.count),"sha256":"\(sha)"},
                {"id":"theme","kind":"music","bytes":\(payload.count),"sha256":"\(sha)"},
                """
                let detail = String(decoding: episodeJSON(), as: UTF8.self)
                    .replacingOccurrences(of: #""assets":["#, with: #""assets":["# + assets)
                return response(request, body: Data(detail.utf8))
            }
            return response(request, body: episodeJSON())
        }
        let catalogue = try await service.allEpisodes(role: .sua)
        return (service, stub, clock, try XCTUnwrap(catalogue.first), root)
    }

    func testOnlyEntryPicturesUseCellularAndBundledMusicIsNotFetched() async throws {
        let (service, _, _, summary, _) = try await plansFixture(extraMedia: true)
        let plans = try await service.backgroundAssets(for: summary, checkpoint: nil)
        XCTAssertEqual(plans.filter(\.entryPicture).map(\.assetID), ["bg"])
        XCTAssertEqual(plans.filter { !$0.entryPicture }.map(\.assetID), ["voice", "other"])
    }

    func testBackgroundTransferReusesPlaybackFileAndExpires() async throws {
        let (service, stub, clock, summary, root) = try await plansFixture()
        let plans = try await service.backgroundAssets(for: summary, checkpoint: nil)
        let item = try XCTUnwrap(plans.first)
        XCTAssertTrue(item.entryPicture)
        XCTAssertFalse(item.preview)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(item), as: UTF8.self).contains("test-session"))
        let file = root.appendingPathComponent("download")
        try payload.write(to: file)
        let http = try XCTUnwrap(HTTPURLResponse(url: item.url, statusCode: 200, httpVersion: nil, headerFields: nil))
        try await service.acceptBackgroundAsset(item, file: file, response: http)
        stub.reset()
        let remaining = try await service.backgroundAssets(for: summary, checkpoint: nil)
        XCTAssertTrue(remaining.isEmpty)
        let detail = await service.cachedEpisode(matching: summary)
        let episode = try XCTUnwrap(detail)
        let playback = try await service.downloadAsset(episode: episode, asset: XCTUnwrap(episode.asset("bg")))
        XCTAssertEqual(try Data(contentsOf: playback), payload)
        XCTAssertTrue(stub.requests.isEmpty)
        clock.now = clock.now.addingTimeInterval(SpaceEpisodeService.offlineCacheLifetime + 1)
        await service.removeExpiredMedia()
        XCTAssertFalse(FileManager.default.fileExists(atPath: playback.path))
    }

    func testBackgroundPreviewNeedsNoGatedDetail() async throws {
        let (service, stub, _, summary, root) = try await plansFixture(locked: true)
        stub.reset()
        let plans = try await service.backgroundAssets(for: summary, checkpoint: nil)
        XCTAssertEqual(plans.count, 1)
        let item = try XCTUnwrap(plans.first)
        XCTAssertTrue(item.preview)
        let file = root.appendingPathComponent("download")
        try payload.write(to: file)
        let http = try XCTUnwrap(HTTPURLResponse(url: item.url, statusCode: 200, httpVersion: nil, headerFields: nil))
        try await service.acceptBackgroundAsset(item, file: file, response: http)
        let cached = try await service.previewData(for: summary)
        XCTAssertEqual(cached, payload)
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testBackgroundRejectsCorruptionAndLateUnpublishedDownloads() async throws {
        let (service, _, _, summary, root) = try await plansFixture()
        let plans = try await service.backgroundAssets(for: summary, checkpoint: nil)
        let item = try XCTUnwrap(plans.first)
        let file = root.appendingPathComponent("download")
        try Data(repeating: 0, count: payload.count).write(to: file)
        let http = try XCTUnwrap(HTTPURLResponse(url: item.url, statusCode: 200, httpVersion: nil, headerFields: nil))
        do {
            try await service.acceptBackgroundAsset(item, file: file, response: http)
            XCTFail("Unverified media must not enter the player cache")
        } catch SpaceEpisodeServiceError.assetVerificationFailed { }
        try payload.write(to: file)
        let gone = try XCTUnwrap(HTTPURLResponse(url: item.url, statusCode: 410, httpVersion: nil, headerFields: nil))
        try await service.acceptBackgroundAsset(item, file: file, response: gone)
        try await service.acceptBackgroundAsset(item, file: file, response: http)
        let list = await service.cachedEpisodes(role: .sua)
        XCTAssertNil(list)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("assets/sua-rain-01/v1/bg.jpg").path))
    }
}
