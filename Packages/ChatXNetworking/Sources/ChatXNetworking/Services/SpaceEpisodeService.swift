import CryptoKit
import Foundation
import ChatXCore

public enum SpaceEpisodeServiceError: Error, Sendable {
    case invalidResponse
    case server(status: Int)
    case assetVerificationFailed(assetId: String)
    /// The episode was unpublished (404/410): caches were purged and
    /// the caller should refresh its list instead of retrying.
    case unpublished(status: Int)
}

/// Refuses redirects that leave the trusted gateway origin. Attached
/// to the service's own session; injected sessions (tests) are covered
/// by the final-URL check after every fetch instead.
private final class TrustedRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let baseURL: URL
    init(baseURL: URL) { self.baseURL = baseURL }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url,
              SpaceEpisode.redirectAllowed(to: url, baseURL: baseURL) else {
            // Returning nil hands the 3xx back as the response, which
            // the caller rejects as a server error.
            completionHandler(nil)
            return
        }
        var next = request
        // Credentials never ride a redirect, even a same-host one.
        next.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(next)
    }
}

/// Read-only client for published remote space episodes.
///
/// The app never holds studio credentials: catalogue requests carry
/// the normal account session when signed in, and public asset
/// downloads carry no credential at all. Asset URLs must resolve to
/// the gateway's own HTTPS origin (see
/// `SpaceEpisode.isTrustedAssetURL`), redirects may not leave it,
/// and a downloaded asset is used only after its declared size and
/// SHA-256 verify — a failed asset is discarded, never streamed from
/// its original URL as a fallback.
///
/// Unpublishing is honoured immediately: a 404/410 on the list, the
/// detail or an asset deletes the cached detail, list index and
/// downloaded assets and throws `.unpublished`. Cache-first entry and
/// offline fallback share one freshness deadline. Validation requests
/// still surface HTTP errors and never turn them into cached successes.
public actor SpaceEpisodeService {
    public static let shared = SpaceEpisodeService()

    /// How long a cached list/detail may stand in for the network
    /// when the device is offline. Past this, an unreachable gateway
    /// is an error, not a licence to play stale catalogue data.
    public static let offlineCacheLifetime: TimeInterval = 7 * 24 * 60 * 60

    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let baseURL: URL
    private let transport: Transport
    private let authorizationHeader: @Sendable () -> String?
    private let cacheRoot: URL
    private let now: @Sendable () -> Date

    public init(baseURL: URL = GatewayBaseURL.current,
                session: URLSession? = nil,
                cacheRoot: URL? = nil,
                authorizationHeader: (@Sendable () -> String?)? = nil,
                transport: Transport? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.baseURL = baseURL
        self.cacheRoot = cacheRoot ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("velora-space-episodes", isDirectory: true)
        self.authorizationHeader = authorizationHeader ?? { BackendAuth.authorizationHeader }
        self.now = now
        if let transport {
            self.transport = transport
        } else if let session {
            self.transport = { try await session.data(for: $0) }
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 60
            let guarded = URLSession(configuration: configuration,
                                     delegate: TrustedRedirectGuard(baseURL: baseURL),
                                     delegateQueue: nil)
            // The transport closure keeps the guarded session (and
            // its redirect delegate) alive for the service's life.
            self.transport = { try await guarded.data(for: $0) }
        }
    }

    // MARK: - Episodes

    /// Read only previously stamped gateway responses. A cache miss never
    /// starts a request or extends the original offline deadline.
    private func localBody(_ url: URL, prefix: String) -> Data? {
        let file = cacheRoot.appendingPathComponent(prefix + cacheKey(for: url))
        guard let stamp = try? String(contentsOf: file.appendingPathExtension("fetched"), encoding: .utf8),
              let seconds = TimeInterval(stamp) else { return nil }
        let age = now().timeIntervalSince1970 - seconds
        guard (0...Self.offlineCacheLifetime).contains(age) else { return nil }
        return try? Data(contentsOf: file.appendingPathExtension("json"))
    }

    private func listURL(role: FlagshipRole, since: String?, limit: Int, cursor: String?) throws -> URL {
        var components = URLComponents(url: endpoint("v1/space-episodes"),
                                       resolvingAgainstBaseURL: false)
        var query = [URLQueryItem(name: "role", value: role.rawValue),
                     URLQueryItem(name: "limit", value: String(max(1, limit)))]
        if let since, !since.isEmpty { query.append(URLQueryItem(name: "since", value: since)) }
        if let cursor, !cursor.isEmpty { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        components?.queryItems = query
        guard let url = components?.url else { throw SpaceEpisodeServiceError.invalidResponse }
        return url
    }

    private func localPage(role: FlagshipRole, limit: Int, cursor: String?) throws -> SpaceEpisodeList {
        let url = try listURL(role: role, since: nil, limit: limit, cursor: cursor)
        guard let data = localBody(url, prefix: "list-") else {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        return try JSONDecoder().decode(SpaceEpisodeList.self, from: data)
    }

    public func cachedEpisodes(role: FlagshipRole, pageSize: Int = 10) async -> [SpaceEpisodeSummary]? {
        try? await SpaceEpisodeList.collectAll { cursor in
            try await self.localPage(role: role, limit: pageSize, cursor: cursor)
        }
    }

    /// List summaries from the `{code: 0, data: {items, nextCursor}}`
    /// envelope. Summaries have no nodes/assets and cannot be played;
    /// fetch the full package with `episode(id:version:)` on selection.
    public func episodes(role: FlagshipRole, since: String? = nil,
                         limit: Int = 10, cursor: String? = nil) async throws -> SpaceEpisodeList {
        let url = try listURL(role: role, since: since, limit: limit, cursor: cursor)
        do {
            let data = try await cachedGET(url, cacheName: "list-\(cacheKey(for: url))")
            return try JSONDecoder().decode(SpaceEpisodeList.self, from: data)
        } catch SpaceEpisodeServiceError.unpublished(let status) {
            // The catalogue itself is gone: detail caches and
            // downloaded assets must not outlive the index, or an
            // unpublished episode stays playable offline.
            purgeListCaches()
            purgeAllEpisodeCaches()
            throw SpaceEpisodeServiceError.unpublished(status: status)
        }
    }

    /// Every published summary for the role, following `nextCursor`
    /// past the first page so the eleventh episode is reachable.
    public func allEpisodes(role: FlagshipRole, pageSize: Int = 10) async throws -> [SpaceEpisodeSummary] {
        try await SpaceEpisodeList.collectAll { cursor in
            try await self.episodes(role: role, limit: pageSize, cursor: cursor)
        }
    }

    private func detailURL(id: String, version: Int?) throws -> URL {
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
        return url
    }

    public func cachedEpisode(matching summary: SpaceEpisodeSummary) -> SpaceEpisode? {
        guard summary.isListable,
              let url = try? detailURL(id: summary.episodeId, version: summary.version),
              let data = localBody(url, prefix: "episode-"),
              let episode = SpaceEpisode.decodePlayable(data),
              episode.episodeId == summary.episodeId, episode.version == summary.version,
              episode.flagshipRole == summary.flagshipRole,
              episode.spaceAccess == summary.spaceAccess,
              summary.contentHash == nil || episode.contentHash == summary.contentHash else { return nil }
        return episode
    }

    /// Only the public entry image, never the protected package or dialogue.
    public func previewData(for summary: SpaceEpisodeSummary) async throws -> Data {
        guard let asset = summary.previewAsset, asset.kind == "image",
              SpaceEpisode.declaresSHA256(asset),
              let url = SpaceEpisode.assetEndpointURL(baseURL: baseURL,
                  episodeId: summary.episodeId, assetId: asset.id, version: summary.version) else {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        let (data, response) = try await transport(URLRequest(url: url))
        let http = try validatedHTTP(response)
        guard http.statusCode == 200, verify(data: data, asset: asset) else {
            throw SpaceEpisodeServiceError.assetVerificationFailed(assetId: asset.id)
        }
        return data
    }

    /// Full package from the `{code: 0, data: {package}}` envelope.
    /// Throws on network failure, a non-zero code, or an unplayable
    /// package, so the host can leave instead of spinning. A 404/410
    /// purges the detail, the list index and the episode's assets.
    public func episode(id: String, version: Int? = nil) async throws -> SpaceEpisode {
        let url = try detailURL(id: id, version: version)
        let data: Data
        do {
            data = try await cachedGET(url, cacheName: "episode-\(cacheKey(for: url))")
        } catch SpaceEpisodeServiceError.unpublished(let status) {
            purgeEpisode(id: id, version: version)
            purgeListCaches()
            throw SpaceEpisodeServiceError.unpublished(status: status)
        }
        guard let episode = SpaceEpisode.decodePlayable(data) else {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        return episode
    }

    // MARK: - Assets

    /// Where an asset will live once downloaded. Deterministic, so
    /// the player can reference the file before the background
    /// prefetch lands it; the file only ever appears there after
    /// verification.
    public func assetFileURL(episode: SpaceEpisode, asset: SpaceEpisode.Asset) -> URL {
        Self.assetFileURL(cacheRoot: cacheRoot, episode: episode, asset: asset)
    }

    static func assetFileURL(cacheRoot: URL, episode: SpaceEpisode,
                             asset: SpaceEpisode.Asset) -> URL {
        let ext = asset.fileName.map { ($0 as NSString).pathExtension } ?? ""
        let name = ext.isEmpty ? sanitized(asset.id) : "\(sanitized(asset.id)).\(sanitized(ext))"
        return cacheRoot
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(sanitized(episode.episodeId), isDirectory: true)
            .appendingPathComponent("v\(episode.version)", isDirectory: true)
            .appendingPathComponent(name)
    }

    /// Resolve the scene in one actor hop, without interleaving a network
    /// refresh or requiring the main actor to schedule each file separately.
    public func playbackPaths(episode: SpaceEpisode, assets: [SpaceEpisode.Asset],
                              firstPicture: String?) -> [String: String] {
        var paths: [String: String] = [:]
        for asset in assets {
            if Task.isCancelled { break }
            if asset.id == firstPicture {
                _ = cachedAssetURL(episode: episode, asset: asset)
            } else {
                pruneExpiredAsset(episode: episode, asset: asset)
            }
            paths[asset.id] = assetFileURL(episode: episode, asset: asset).path
        }
        return paths
    }

    /// Local file for an asset that is already downloaded, verified
    /// and still inside its offline deadline. An asset past the
    /// deadline (or downloaded before deadlines existed, so it has
    /// no stamp) is deleted here rather than served: entry through
    /// a fresh detail must never resurrect arbitrarily old bytes.
    public func cachedAssetURL(episode: SpaceEpisode, asset: SpaceEpisode.Asset) -> URL? {
        let url = assetFileURL(episode: episode, asset: asset)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard assetIsFresh(at: url) else {
            removeAssetFiles(at: url)
            return nil
        }
        guard verify(fileAt: url, asset: asset) else {
            // The player may read this path before the replacement download starts.
            removeAssetFiles(at: url)
            return nil
        }
        return url
    }

    /// Delete a downloaded asset that is past its offline deadline,
    /// without verifying it. The player references scene pictures,
    /// music and effects by their deterministic path, so entry
    /// prunes expired files before building those references —
    /// otherwise a stale file would play before any download check.
    public func pruneExpiredAsset(episode: SpaceEpisode, asset: SpaceEpisode.Asset) {
        let url = assetFileURL(episode: episode, asset: asset)
        if FileManager.default.fileExists(atPath: url.path), !assetIsFresh(at: url) {
            removeAssetFiles(at: url)
        }
    }

    private func assetStampURL(for fileURL: URL) -> URL {
        fileURL.appendingPathExtension("fetched")
    }

    private func assetIsFresh(at fileURL: URL) -> Bool {
        guard let stamp = (try? String(contentsOf: assetStampURL(for: fileURL),
                                        encoding: .utf8))
                .flatMap({ TimeInterval($0) }) else { return false }
        return now().timeIntervalSince(Date(timeIntervalSince1970: stamp))
            <= Self.offlineCacheLifetime
    }

    private func removeAssetFiles(at fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: assetStampURL(for: fileURL))
    }

    /// Download (or reuse) one asset, verifying its declared SHA-256
    /// (mandatory — an asset without one is refused before any fetch)
    /// and size when declared. Only trusted gateway URLs are
    /// fetched. Only gated files on the canonical endpoint carry
    /// session credentials. A candidate that fails verification is
    /// discarded and the next trusted candidate tried; if none
    /// verifies, this throws and the asset is simply absent. The
    /// original URL is never handed back for unverified streaming.
    public func downloadAsset(episode: SpaceEpisode, asset: SpaceEpisode.Asset) async throws -> URL {
        guard SpaceEpisode.declaresSHA256(asset) else {
            throw SpaceEpisodeServiceError.assetVerificationFailed(assetId: asset.id)
        }
        if let cached = cachedAssetURL(episode: episode, asset: asset) { return cached }
        // A corrupt leftover must not be shown while re-downloading.
        let destination = assetFileURL(episode: episode, asset: asset)
        removeAssetFiles(at: destination)
        var candidates: [URL] = []
        let restricted = episode.spaceAccess?.requiresPro(at: now()) == true
        if !restricted, let resolved = SpaceEpisode.resolvedAssetURL(asset.url, baseURL: baseURL) {
            candidates.append(resolved)
        }
        if let endpoint = SpaceEpisode.assetEndpointURL(
            baseURL: baseURL, episodeId: episode.episodeId,
            assetId: asset.id, version: episode.version),
           !candidates.contains(endpoint) {
            candidates.append(endpoint)
        }
        var lastError: Error = SpaceEpisodeServiceError.invalidResponse
        var unpublishedStatus: Int?
        for url in candidates {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 60
                if restricted, let header = authorizationHeader() {
                    request.setValue(header, forHTTPHeaderField: "Authorization")
                }
                let (data, response) = try await transport(request)
                let http = try validatedHTTP(response)
                guard (200...299).contains(http.statusCode) else {
                    throw SpaceEpisodeServiceError.server(status: http.statusCode)
                }
                guard verify(data: data, asset: asset) else {
                    throw SpaceEpisodeServiceError.assetVerificationFailed(assetId: asset.id)
                }
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
                try? String(now().timeIntervalSince1970).write(
                    to: assetStampURL(for: destination),
                    atomically: true, encoding: .utf8)
                return destination
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if case SpaceEpisodeServiceError.server(let status) = error,
                   status == 404 || status == 410 {
                    unpublishedStatus = status
                }
                lastError = error
            }
        }
        // The asset itself is gone from every trusted candidate: the
        // episode was unpublished, so its detail, index and assets
        // are purged instead of lingering for offline playback.
        if let unpublishedStatus {
            purgeEpisode(id: episode.episodeId, version: episode.version)
            purgeListCaches()
            throw SpaceEpisodeServiceError.unpublished(status: unpublishedStatus)
        }
        throw lastError
    }

    // MARK: - Cache purging

    /// Delete one episode version's detail cache and downloaded
    /// assets (unpublished, or replaced). List caches are purged
    /// separately so a refreshed list cannot resurrect it.
    public func purgeEpisode(id: String, version: Int?) {
        let assetsRoot = cacheRoot.appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(Self.sanitized(id), isDirectory: true)
        if let version {
            try? FileManager.default.removeItem(
                at: assetsRoot.appendingPathComponent("v\(version)", isDirectory: true))
        } else {
            try? FileManager.default.removeItem(at: assetsRoot)
        }
        // Detail cache names are URL hashes, so match by prefix scan:
        // every episode-*.json could be this id at another version.
        // The catalogue is small; dropping detail caches wholesale is
        // safer than keeping an unpublished package playable.
        removeCacheFiles(prefix: "episode-")
    }

    public func purgeListCaches() {
        removeCacheFiles(prefix: "list-")
    }

    /// Delete every cached detail and downloaded asset (the whole
    /// catalogue answered 404/410).
    public func purgeAllEpisodeCaches() {
        removeCacheFiles(prefix: "episode-")
        try? FileManager.default.removeItem(
            at: cacheRoot.appendingPathComponent("assets", isDirectory: true))
    }

    private func removeCacheFiles(prefix: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: cacheRoot.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent(name))
        }
    }

    // MARK: - Internals

    private func endpoint(_ path: String) -> URL {
        let basePath = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.percentEncodedPath = basePath + "/" + path
        components?.query = nil
        return components?.url ?? baseURL
    }

    /// The response must be HTTP and its final URL (after any
    /// redirects the session followed) must still be the trusted
    /// gateway origin; otherwise the body is discarded unread.
    private func validatedHTTP(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        if let final = http.url, !SpaceEpisode.isTrustedAssetURL(final, baseURL: baseURL) {
            throw SpaceEpisodeServiceError.invalidResponse
        }
        return http
    }

    /// GET with ETag revalidation against a disk cache.
    ///
    /// - 404/410: cache deleted, `.unpublished` thrown. An
    ///   unpublished episode never comes back from disk.
    /// - Other HTTP errors: thrown; the cache is kept for a later
    ///   offline window but not served over a live server answer.
    /// - Network failure (URLError): cache served only while younger
    ///   than `offlineCacheLifetime`; expired cache is deleted.
    private func cachedGET(_ url: URL, cacheName: String) async throws -> Data {
        let bodyURL = cacheRoot.appendingPathComponent(cacheName + ".json")
        let etagURL = cacheRoot.appendingPathComponent(cacheName + ".etag")
        let stampURL = cacheRoot.appendingPathComponent(cacheName + ".fetched")
        let cachedBody = try? Data(contentsOf: bodyURL)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let header = authorizationHeader() {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        if cachedBody != nil, let etag = try? String(contentsOf: etagURL, encoding: .utf8),
           !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await transport(request)
            let http = try validatedHTTP(response)
            if http.statusCode == 304, let cachedBody {
                writeStamp(stampURL)
                return cachedBody
            }
            if http.statusCode == 404 || http.statusCode == 410 {
                for file in [bodyURL, etagURL, stampURL] {
                    try? FileManager.default.removeItem(at: file)
                }
                throw SpaceEpisodeServiceError.unpublished(status: http.statusCode)
            }
            guard (200...299).contains(http.statusCode) else {
                throw SpaceEpisodeServiceError.server(status: http.statusCode)
            }
            try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
            // A gated detail must never be replayed from a shared cache.
            if http.value(forHTTPHeaderField: "Cache-Control")?.contains("no-store") == true {
                return data
            }
            try? data.write(to: bodyURL, options: .atomic)
            if let etag = http.value(forHTTPHeaderField: "ETag") {
                try? etag.write(to: etagURL, atomically: true, encoding: .utf8)
            } else {
                try? FileManager.default.removeItem(at: etagURL)
            }
            writeStamp(stampURL)
            return data
        } catch let error as SpaceEpisodeServiceError {
            throw error
        } catch {
            if Task.isCancelled || error is CancellationError {
                throw CancellationError()
            }
            // Only a transport-level failure counts as offline. A
            // decoding or programming error must not resurrect cache.
            guard error is URLError, let cachedBody else { throw error }
            let fetchedAt = (try? String(contentsOf: stampURL, encoding: .utf8))
                .flatMap { TimeInterval($0) }
                .map { Date(timeIntervalSince1970: $0) }
            // Caches written before stamps existed are treated as
            // fresh once, then stamped by the next successful fetch;
            // they cannot outlive one offline window from first use
            // because serving them stamps them now.
            if let fetchedAt {
                guard now().timeIntervalSince(fetchedAt) <= Self.offlineCacheLifetime else {
                    for file in [bodyURL, etagURL, stampURL] {
                        try? FileManager.default.removeItem(at: file)
                    }
                    throw error
                }
            } else {
                writeStamp(stampURL)
            }
            return cachedBody
        }
    }

    private func writeStamp(_ url: URL) {
        try? FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        try? String(now().timeIntervalSince1970).write(to: url, atomically: true, encoding: .utf8)
    }

    private func cacheKey(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func sanitized(_ component: String) -> String {
        let cleaned = component.map { character -> Character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
                ? character : "_"
        }
        let result = String(cleaned)
        return result.isEmpty ? "asset" : result
    }

    private func verify(data: Data, asset: SpaceEpisode.Asset) -> Bool {
        // A declared size must match exactly; a non-positive
        // declaration is a broken package, not "unknown size".
        if let bytes = asset.bytes, bytes <= 0 || Int64(data.count) != bytes { return false }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return SpaceEpisode.sha256Matches(expected: asset.sha256, actualHex: digest)
    }

    private func verify(fileAt url: URL, asset: SpaceEpisode.Asset) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return verify(data: data, asset: asset)
    }
}
