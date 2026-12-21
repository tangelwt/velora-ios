import Foundation

public final class BackendCreatorCompanionService: CreatorCompanionService, @unchecked Sendable {
    private let baseURL: URL
    private let authorizationHeader: @Sendable () -> String?
    private let performRequest: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public convenience init(baseURL: URL = GatewayBaseURL.current) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: config)
        self.init(baseURL: baseURL, authorizationHeader: { BackendAuth.authorizationHeader }) { request in
            try await session.data(for: request)
        }
    }

    init(
        baseURL: URL,
        authorizationHeader: @escaping @Sendable () -> String?,
        performRequest: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) {
        self.baseURL = baseURL
        self.authorizationHeader = authorizationHeader
        self.performRequest = performRequest
    }

    public func publicCompanions(limit: Int = 50) async throws -> [PublicCompanionDTO] {
        try await getCompanions(path: "v1/companions/public", limit: limit)
    }

    public func ranking(limit: Int = 50) async throws -> [PublicCompanionDTO] {
        try await getCompanions(path: "v1/companions/ranking", limit: limit)
    }

    public func rankingPage(limit: Int, cursor: String?) async throws -> PublicCompanionPage {
        var options = [URLQueryItem(name: "paged", value: "1")]
        if let cursor { options.append(URLQueryItem(name: "cursor", value: cursor)) }
        let page = try await getCompanionList(path: "v1/companions/ranking", limit: limit, options: options)
        guard page.hasPagination || cursor == nil else { throw CreatorCompanionError.invalidResponse }
        return PublicCompanionPage(companions: page.companions, nextCursor: page.nextCursor)
    }

    public func discoverFeedPage(limit: Int, cursor: String?) async throws -> DiscoverFeedPage {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v2/companions/feed"), resolvingAgainstBaseURL: false
        )
        var query = [URLQueryItem(name: "limit", value: "\(limit)")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        components?.queryItems = query
        guard let url = components?.url else { throw CreatorCompanionError.invalidResponse }
        guard let header = authorizationHeader() else { throw CreatorCompanionError.httpError(401) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"
        request.setValue(header, forHTTPHeaderField: "Authorization")

        let (data, response) = try await performRequest(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else { throw CreatorCompanionError.httpError(statusCode) }
        let envelope = try JSONDecoder().decode(DiscoverFeedEnvelope.self, from: data)
        guard envelope.code == 0 else { throw CreatorCompanionError.backend("code=\(envelope.code)") }
        return envelope.data
    }

    public func recordDiscoverEvents(feedID: String, events: [DiscoverFeedEvent]) async throws {
        guard !events.isEmpty else { return }
        guard let header = authorizationHeader() else { throw CreatorCompanionError.httpError(401) }
        let envelope: ReportEnvelope = try await post(
            path: "v2/companions/events",
            body: DiscoverEventsRequest(feedID: feedID, events: events),
            acceptedStatusCodes: [200],
            authorization: header
        )
        guard envelope.code == 0 else { throw CreatorCompanionError.backend("code=\(envelope.code)") }
    }

    public func submit(_ request: CompanionSubmitRequest) async throws -> PublicCompanionDTO {
        let envelope: CompanionEnvelope = try await post(path: "v1/companions/submit", body: request, acceptedStatusCodes: [201])
        return envelope.data.companion
    }

    public func unpublish(_ request: CompanionUnpublishRequest) async throws {
        let _: ReportEnvelope = try await post(path: "v1/companions/unpublish", body: request, acceptedStatusCodes: [200])
    }

    public func adoptedCompanions(userId: String) async throws -> AdoptedCompanions {
        struct AdoptedRequest: Encodable {
            let userId: String
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }
        let envelope: CompanionListEnvelope = try await post(
            path: "v1/companions/adopted",
            body: AdoptedRequest(userId: userId),
            acceptedStatusCodes: [200]
        )
        guard envelope.code == 0 else {
            throw CreatorCompanionError.backend("code=\(envelope.code)")
        }
        return AdoptedCompanions(
            companions: envelope.data.companions,
            deletedCompanionIDs: envelope.data.deletedCompanionIDs
        )
    }

    public func deleteChattedCompanion(companionId: String) async throws {
        struct Request: Encodable {
            let companionId: String
            enum CodingKeys: String, CodingKey { case companionId = "companion_id" }
        }
        let envelope: ReportEnvelope = try await post(
            path: "v1/companions/chatted/delete",
            body: Request(companionId: companionId),
            acceptedStatusCodes: [200]
        )
        // HTTP 200 with a non-zero envelope code is a server-side failure,
        // not a successful delete (owner report 2026-12-21).
        guard envelope.code == 0 else {
            throw CreatorCompanionError.backend("code=\(envelope.code)")
        }
    }

    public func report(_ request: CompanionReportRequest) async throws {
        let _: ReportEnvelope = try await post(path: "v1/companions/report", body: request, acceptedStatusCodes: [200])
    }

    public func moderate(companionId: String, status: String, reason: String) async throws {
        struct Request: Encodable {
            let companionId: String
            let status: String
            let reason: String
            enum CodingKeys: String, CodingKey {
                case companionId = "companion_id"
                case status, reason
            }
        }
        let _: CompanionEnvelope = try await post(
            path: "v1/companions/moderate",
            body: Request(companionId: companionId, status: status, reason: reason),
            acceptedStatusCodes: [200]
        )
    }

    public func blockCreator(creatorId: String, blocked: Bool = true) async throws {
        struct Request: Encodable {
            let creatorId: String
            let blocked: Bool
            enum CodingKeys: String, CodingKey { case creatorId = "creator_id"; case blocked }
        }
        let _: ReportEnvelope = try await post(
            path: "v1/creators/block",
            body: Request(creatorId: creatorId, blocked: blocked),
            acceptedStatusCodes: [200]
        )
    }

    private func getCompanions(path: String, limit: Int) async throws -> [PublicCompanionDTO] {
        try await getCompanionList(path: path, limit: limit).companions
    }

    private func getCompanionList(
        path: String, limit: Int, options: [URLQueryItem] = []
    ) async throws -> CompanionListEnvelope.DataPayload {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "\(limit)")] + options
        guard let url = components?.url else { throw CreatorCompanionError.invalidResponse }
        var request = URLRequest(url: url)
        if !options.isEmpty { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.httpMethod = "GET"
        request.setValue(authorizationHeader(), forHTTPHeaderField: "Authorization")

        let (data, response) = try await performRequest(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else { throw CreatorCompanionError.httpError(statusCode) }
        let envelope = try JSONDecoder().decode(CompanionListEnvelope.self, from: data)
        guard envelope.code == 0 else { throw CreatorCompanionError.backend("code=\(envelope.code)") }
        return envelope.data
    }

    private func post<Body: Encodable, Response: Decodable>(
        path: String,
        body: Body,
        acceptedStatusCodes: Set<Int>,
        authorization: String? = nil
    ) async throws -> Response {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue(authorization ?? authorizationHeader(), forHTTPHeaderField: "Authorization")
        let (data, response) = try await performRequest(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard acceptedStatusCodes.contains(statusCode) else {
            if statusCode == 413, GatewayErrorPayload.errorCode(from: data) == "COMPANION_REVIEW_TEXT_TOO_LARGE" {
                throw CreatorCompanionError.reviewTextTooLarge
            }
            if let backend = try? JSONDecoder().decode(BackendErrorEnvelope.self, from: data) {
                throw CreatorCompanionError.backend(backend.message)
            }
            throw CreatorCompanionError.httpError(statusCode)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}

private struct DiscoverFeedEnvelope: Decodable {
    let code: Int
    let data: DiscoverFeedPage
}

private struct DiscoverEventsRequest: Encodable {
    let feedID: String
    let events: [DiscoverFeedEvent]

    enum CodingKeys: String, CodingKey {
        case feedID = "feed_id"
        case events
    }
}

private struct CompanionListEnvelope: Decodable {
    let code: Int
    let data: DataPayload

    struct DataPayload: Decodable {
        let companions: [PublicCompanionDTO]
        let nextCursor: String?
        let hasPagination: Bool
        // Web-delete tombstones (adopted endpoint only; absent elsewhere).
        let deletedCompanionIDs: [String]

        private enum CodingKeys: String, CodingKey {
            case companions
            case nextCursor = "next_cursor"
            case deletedCompanionIDs = "deleted_companion_ids"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            companions = try values.decode([PublicCompanionDTO].self, forKey: .companions)
            nextCursor = try values.decodeIfPresent(String.self, forKey: .nextCursor)
            hasPagination = values.contains(.nextCursor)
            deletedCompanionIDs = try values.decodeIfPresent([String].self, forKey: .deletedCompanionIDs) ?? []
        }
    }
}

private struct CompanionEnvelope: Decodable {
    let code: Int
    let data: DataPayload

    struct DataPayload: Decodable {
        let companion: PublicCompanionDTO
    }
}

private struct ReportEnvelope: Decodable {
    let code: Int
}

private struct BackendErrorEnvelope: Decodable {
    let code: Int
    let message: String
}
