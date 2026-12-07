import Foundation

public final class BackendCreatorCompanionService: CreatorCompanionService, @unchecked Sendable {
    private let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = GatewayBaseURL.current) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config)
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
        guard page.hasPagination else { throw CreatorCompanionError.invalidResponse }
        return PublicCompanionPage(companions: page.companions, nextCursor: page.nextCursor)
    }

    public func submit(_ request: CompanionSubmitRequest) async throws -> PublicCompanionDTO {
        let envelope: CompanionEnvelope = try await post(path: "v1/companions/submit", body: request, acceptedStatusCodes: [201])
        return envelope.data.companion
    }

    public func unpublish(_ request: CompanionUnpublishRequest) async throws {
        let _: ReportEnvelope = try await post(path: "v1/companions/unpublish", body: request, acceptedStatusCodes: [200])
    }

    public func adoptedCompanions(userId: String) async throws -> [PublicCompanionDTO] {
        struct AdoptedRequest: Encodable {
            let userId: String
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }
        let envelope: CompanionListEnvelope = try await post(
            path: "v1/companions/adopted",
            body: AdoptedRequest(userId: userId),
            acceptedStatusCodes: [200]
        )
        return envelope.data.companions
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
        BackendAuth.attach(to: &request)

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else { throw CreatorCompanionError.httpError(statusCode) }
        let envelope = try JSONDecoder().decode(CompanionListEnvelope.self, from: data)
        guard envelope.code == 0 else { throw CreatorCompanionError.backend("code=\(envelope.code)") }
        return envelope.data
    }

    private func post<Body: Encodable, Response: Decodable>(
        path: String,
        body: Body,
        acceptedStatusCodes: Set<Int>
    ) async throws -> Response {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        BackendAuth.attach(to: &request)
        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard acceptedStatusCodes.contains(statusCode) else {
            if let backend = try? JSONDecoder().decode(BackendErrorEnvelope.self, from: data) {
                throw CreatorCompanionError.backend(backend.message)
            }
            throw CreatorCompanionError.httpError(statusCode)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }
}

private struct CompanionListEnvelope: Decodable {
    let code: Int
    let data: DataPayload

    struct DataPayload: Decodable {
        let companions: [PublicCompanionDTO]
        let nextCursor: String?
        let hasPagination: Bool

        private enum CodingKeys: String, CodingKey {
            case companions
            case nextCursor = "next_cursor"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            companions = try values.decode([PublicCompanionDTO].self, forKey: .companions)
            nextCursor = try values.decodeIfPresent(String.self, forKey: .nextCursor)
            hasPagination = values.contains(.nextCursor)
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
