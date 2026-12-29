import Foundation
import XCTest
import ChatXCore
@testable import ChatXNetworking

private final class PublishedThenWithdrawn: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        let withdrawn = request.value(forHTTPHeaderField: "If-None-Match") != nil
        let response = HTTPURLResponse(url: request.url!, statusCode: withdrawn ? 404 : 200,
            httpVersion: nil, headerFields: ["ETag": "\"initial\""])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":0,"data":{"items":[]}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class SpaceEpisodeServiceTests: XCTestCase {
    func testExplicitWithdrawalNeverResurrectsCachedResponse() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PublishedThenWithdrawn.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = SpaceEpisodeService(baseURL: URL(string: "https://example.invalid")!,
                                          session: session, cacheRoot: root)
        let list = try await service.episodes(role: .vivienne)
        XCTAssertTrue(list.summaries.isEmpty)
        do {
            _ = try await service.episodes(role: .vivienne)
            XCTFail("A 404 must not be treated as an offline success")
        } catch SpaceEpisodeServiceError.server(status: 404) {}
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }
}
