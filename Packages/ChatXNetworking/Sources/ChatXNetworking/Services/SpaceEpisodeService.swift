import CryptoKit
import Foundation
import ChatXCore

public enum SpaceEpisodeServiceError: Error, Sendable {
    case invalidResponse
    case server(status: Int)
    case assetVerificationFailed(assetId: String)
}

/// Read-only client for published remote space episodes.
///
/// The app never holds studio credentials: requests carry the normal
/// account session when signed in and nothing when signed out. Every
/// failure is the caller's cue to keep the bundled acts — this service
/// throws instead of inventing content, and serves its disk cache when
/// the network is gone so a downloaded episode stays playable offline.
public actor SpaceEpisodeService {
    public static let shared = SpaceEpisodeService()

    private let baseURL: URL
    private let session: URLSession
    private let cacheRoot: URL

    public init(baseURL: URL = GatewayBaseURL.current,
                session: URLSession = .shared,
                cacheRoot: URL? = nil) {
        self.baseURL = baseURL
        self.session = session
        self.cacheRoot = cacheRoot ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("velora-space-episodes", isDirectory: true)
    }

    // MARK: - Episodes

    /// List summaries from the `{code: 0, data: {items, nextCursor}}`
    /// envelope. Summaries have no nodes/assets and cannot be played;
    /// fetch the full package with `episode(id:version:)` on selection.
    public func episodes(role: FlagshipRole, since: String? = nil,
                         limit: Int = 10, cursor: String? = nil) async throws -> SpaceEpisodeList {
        var components = URLComponents(url: endpoint("v1/space-episodes"),
                                       resolvingAgainstBaseURL: false)
        var query = [URLQueryItem(name: "role", value: role.rawValue),
                     URLQueryItem(name: "limit", value: String(max(1, limit)))]
        if let since, !since.isEmpty { query.append(URLQueryItem(name: "since", value: since)) }
        if let cursor, !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        components?.queryItems = query
        guard let url = components?.url else { throw SpaceEpisodeServiceError.invalidResponse }
        let data = try await cachedGET(url, cacheName: "list-\(cacheKey(for: url))")
        return try JSONDecoder().decode(SpaceEpisodeList.self, from: data)
    }

    /// Full package from the `{code: 0, data: {package}}` envelope.
    /// Throws on network failure, a non-zero code, or an unplayable
    /// package, so the host can leave instead of spinning.
    public func episode(id: String, version: Int? = nil) async throws -> SpaceEpisode {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let escaped = id.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        var components = URLComponents(url: endpoint("v1/space-episodes/\(escaped)"),
                                       resolvingAgainstBaseURL: false)
        if let version {
            components?.queryItems = [URLQueryItem(name: "version", value: String(version))]
        }
        guard let url = components?.url else { throw SpaceEpisodeServiceError.invalidResponse }
        let data = try await cachedGET(url, cacheName: "episode-\(cacheKey(for: url))")
        guard let episode = SpaceEpisode.decodePlayable(data) else {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        return episode
    }

    // MARK: - Assets

    /// Local file for an asset that is already downloaded and verified.
    public func cachedAssetURL(episode: SpaceEpisode, asset: SpaceEpisode.Asset) -> URL? {
        let url = assetFileURL(episode: episode, asset: asset)
        guard FileManager.default.fileExists(atPath: url.path),
              verify(fileAt: url, asset: asset) else { return nil }
        return url
    }

    /// Download (or reuse) one asset, verifying size and SHA-256 when the
    /// package declares them. Tries the package's relative `url` first,
    /// then the canonical asset endpoint.
    public func downloadAsset(episode: SpaceEpisode, asset: SpaceEpisode.Asset) async throws -> URL {
        if let cached = cachedAssetURL(episode: episode, asset: asset) { return cached }
        var candidates: [URL] = []
        if let resolved = SpaceEpisode.resolvedAssetURL(asset.url, baseURL: baseURL) {
            candidates.append(resolved)
        }
        if let endpoint = SpaceEpisode.assetEndpointURL(
            baseURL: baseURL, episodeId: episode.episodeId,
            assetId: asset.id, version: episode.version),
           !candidates.contains(endpoint) {
            candidates.append(endpoint)
        }
        var lastError: Error = SpaceEpisodeServiceError.invalidResponse
        for url in candidates {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                BackendAuth.attach(to: &request)
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw SpaceEpisodeServiceError.invalidResponse
                }
                guard (200...299).contains(http.statusCode) else {
                    throw SpaceEpisodeServiceError.server(status: http.statusCode)
                }
                guard verify(data: data, asset: asset) else {
                    throw SpaceEpisodeServiceError.assetVerificationFailed(assetId: asset.id)
                }
                let destination = assetFileURL(episode: episode, asset: asset)
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
                return destination
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    // MARK: - Internals

    private func endpoint(_ path: String) -> URL {
        let basePath = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.percentEncodedPath = basePath + "/" + path
        components?.query = nil
        return components?.url ?? baseURL
    }

    /// GET with ETag revalidation against a disk cache. A network failure
    /// with a cache present serves the cache; without one it throws.
    private func cachedGET(_ url: URL, cacheName: String) async throws -> Data {
        let bodyURL = cacheRoot.appendingPathComponent(cacheName + ".json")
        let etagURL = cacheRoot.appendingPathComponent(cacheName + ".etag")
        let cachedBody = try? Data(contentsOf: bodyURL)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        BackendAuth.attach(to: &request)
        if cachedBody != nil, let etag = try? String(contentsOf: etagURL, encoding: .utf8),
           !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw SpaceEpisodeServiceError.invalidResponse
            }
            if http.statusCode == 304, let cachedBody { return cachedBody }
            guard (200...299).contains(http.statusCode) else {
                throw SpaceEpisodeServiceError.server(status: http.statusCode)
            }
            try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            try? data.write(to: bodyURL, options: .atomic)
            if let etag = http.value(forHTTPHeaderField: "ETag") {
                try? etag.write(to: etagURL, atomically: true, encoding: .utf8)
            } else {
                try? FileManager.default.removeItem(at: etagURL)
            }
            return data
        } catch {
            if let cachedBody { return cachedBody }
            throw error
        }
    }

    private func cacheKey(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func assetFileURL(episode: SpaceEpisode, asset: SpaceEpisode.Asset) -> URL {
        let ext = asset.fileName.map { ($0 as NSString).pathExtension } ?? ""
        let name = ext.isEmpty ? sanitized(asset.id) : "\(sanitized(asset.id)).\(sanitized(ext))"
        return cacheRoot
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(sanitized(episode.episodeId), isDirectory: true)
            .appendingPathComponent("v\(episode.version)", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func sanitized(_ component: String) -> String {
        let cleaned = component.map { character -> Character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
                ? character : "_"
        }
        let result = String(cleaned)
        return result.isEmpty ? "asset" : result
    }

    private func verify(data: Data, asset: SpaceEpisode.Asset) -> Bool {
        if let bytes = asset.bytes, bytes > 0, Int64(data.count) != bytes { return false }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return SpaceEpisode.sha256Matches(expected: asset.sha256, actualHex: digest)
    }

    private func verify(fileAt url: URL, asset: SpaceEpisode.Asset) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return verify(data: data, asset: asset)
    }
}
