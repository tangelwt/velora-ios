import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct CompanionCatalogEntry: Codable, Equatable, Sendable {
    public let id: String
    public let version: String
    public let avatarHash: String?
    public let deleted: Bool

    enum CodingKeys: String, CodingKey {
        case id, version, deleted
        case avatarHash = "avatar_sha256"
    }
}

public struct CompanionCatalogRole: Codable, Equatable, Sendable {
    public let version: String
    public let avatarHash: String?
    public let companion: PublicCompanionDTO

    enum CodingKeys: String, CodingKey {
        case version, companion
        case avatarHash = "avatar_sha256"
    }
}

public struct CompanionCatalogSnapshot: Codable, Sendable {
    public let entries: [CompanionCatalogEntry]
    fileprivate var records: [String: CompanionCatalogRole]
    fileprivate var etag: String?

    // Rebuild file URLs from the current app container. Never persist absolute paths.
    public fileprivate(set) var avatarFiles: [String: URL] = [:]
    private enum CodingKeys: String, CodingKey { case entries, records, etag }

    public var roles: [CompanionCatalogRole] {
        entries.compactMap { $0.deleted ? nil : records[$0.id] }
    }

    public var activeIDs: Set<String> {
        Set(entries.lazy.filter { !$0.deleted }.map(\.id))
    }
}

public enum CompanionCatalogError: Error, Equatable {
    case http(Int)
    case invalidResponse
    case invalidAvatar
}

/// The public catalog transport deliberately has no session or subscription headers.
public struct CompanionCatalogClient: Sendable {
    private let baseURL: URL
    private let request: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(baseURL: URL) {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        self.init(baseURL: baseURL) { try await session.data(for: $0) }
    }

    init(
        baseURL: URL,
        request: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) {
        self.baseURL = baseURL
        self.request = request
    }

    fileprivate func manifest(ifNoneMatch etag: String?) async throws -> (entries: [CompanionCatalogEntry], etag: String?)? {
        var query = URLRequest(url: baseURL.appendingPathComponent("v2/companions/catalog"))
        query.setValue(etag, forHTTPHeaderField: "If-None-Match")
        let (data, response) = try await request(query)
        guard let http = response as? HTTPURLResponse else { throw CompanionCatalogError.invalidResponse }
        if http.statusCode == 304, etag != nil { return nil }
        guard http.statusCode == 200 else { throw CompanionCatalogError.http(http.statusCode) }
        let manifest = try payload(Manifest.self, from: data)
        return (manifest.items, http.value(forHTTPHeaderField: "ETag"))
    }

    fileprivate func roles(ids: [String]) async throws -> [CompanionCatalogRole] {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v2/companions/catalog/roles"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = ids.map { URLQueryItem(name: "id", value: $0) }
        guard let url = components?.url else { throw CompanionCatalogError.invalidResponse }
        let (data, response) = try await request(URLRequest(url: url))
        try requireOK(response)
        return try payload(RoleList.self, from: data).roles
    }

    fileprivate func avatar(at url: URL) async throws -> Data {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil
        else { throw CompanionCatalogError.invalidAvatar }
        let (data, response) = try await request(URLRequest(url: url))
        try requireOK(response)
        guard response.url?.scheme == "https",
              !data.isEmpty, data.count <= 16 * 1024 * 1024,
              Self.acceptsImage(data, mimeType: response.mimeType)
        else { throw CompanionCatalogError.invalidAvatar }
        return data
    }

    /// The seed CDN can serve WebP as binary. Do not accept arbitrary binary
    /// downloads. The store also checks the manifest digest before committing.
    public static func acceptsImage(_ data: Data, mimeType: String?) -> Bool {
        let type = mimeType?.lowercased()
        if type?.hasPrefix("image/") == true { return true }
        guard type == "application/octet-stream", data.count >= 20,
              data.starts(with: "RIFF".utf8),
              data.dropFirst(8).starts(with: "WEBP".utf8),
              ["VP8 ", "VP8L", "VP8X"].contains(String(decoding: data.dropFirst(12).prefix(4), as: UTF8.self))
        else { return false }
        let length = data.dropFirst(4).prefix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
        guard length == data.count - 8 else { return false }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetCount(source) > 0 else { return false }
        #endif
        return true
    }

    private func requireOK(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw CompanionCatalogError.http(status) }
    }

    private func payload<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let envelope = try JSONDecoder().decode(Envelope<Value>.self, from: data)
        guard envelope.code == 0 else { throw CompanionCatalogError.invalidResponse }
        return envelope.data
    }

    private struct Manifest: Decodable { let items: [CompanionCatalogEntry] }
    private struct RoleList: Decodable { let roles: [CompanionCatalogRole] }
    private struct Envelope<Value: Decodable>: Decodable {
        let code: Int
        let data: Value
    }
}

/// Only catalog data and verified public avatar bytes live under this directory.
/// Conversation and memory storage are intentionally outside its reach.
public actor CompanionCatalogStore {
    public static let firstPageCount = 20
    private nonisolated let directory: URL
    private let digest: @Sendable (Data) -> String
    private var isSyncing = false

    public init(directory: URL, digest: @escaping @Sendable (Data) -> String) {
        self.directory = directory
        self.digest = digest
    }

    private nonisolated var indexURL: URL { directory.appendingPathComponent("catalog.json") }
    private nonisolated var avatarsDirectory: URL { directory.appendingPathComponent("avatars", isDirectory: true) }

    public nonisolated func cachedSnapshot() -> CompanionCatalogSnapshot? {
        guard let data = try? Data(contentsOf: indexURL),
              var snapshot = try? JSONDecoder().decode(CompanionCatalogSnapshot.self, from: data),
              Self.isValid(snapshot.entries) else { return nil }
        // One directory listing at launch instead of a stat per role on every SwiftUI redraw.
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: avatarsDirectory.path)) ?? [])
        for hash in snapshot.records.values.compactMap(\.avatarHash) where Self.isSHA256(hash) && names.contains(hash) {
            snapshot.avatarFiles[hash] = avatarsDirectory.appendingPathComponent(hash)
        }
        return snapshot
    }

    public nonisolated func avatarFile(hash: String?) -> URL? {
        guard let hash, Self.isSHA256(hash) else { return nil }
        let url = avatarsDirectory.appendingPathComponent(hash)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A 304 still retries incomplete role/asset downloads. A new manifest is
    /// committed before downloads begin so a tombstone takes effect immediately.
    public func synchronize(
        using client: CompanionCatalogClient,
        onUpdate: @Sendable (CompanionCatalogSnapshot) async -> Void
    ) async throws {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        var snapshot = cachedSnapshot()
        if let response = try await client.manifest(ifNoneMatch: snapshot?.etag) {
            guard Self.isValid(response.entries) else { throw CompanionCatalogError.invalidResponse }
            let previous = snapshot?.records ?? [:]
            let active = Set(response.entries.lazy.filter { !$0.deleted }.map(\.id))
            var next = CompanionCatalogSnapshot(
                entries: response.entries,
                records: previous.filter { active.contains($0.key) },
                etag: response.etag
            )
            let hashes = Set(next.records.values.compactMap(\.avatarHash))
            next.avatarFiles = snapshot?.avatarFiles.filter { hashes.contains($0.key) } ?? [:]
            try persist(next)
            await onUpdate(next)
            snapshot = next
        }
        guard var current = snapshot else { throw CompanionCatalogError.invalidResponse }

        let active = current.entries.filter { !$0.deleted }
        for start in stride(from: 0, to: active.count, by: Self.firstPageCount) {
            try Task.checkCancellation()
            let entries = active[start ..< min(start + Self.firstPageCount, active.count)]
            let needsDetail = entries.filter { entry in
                let cached = current.records[entry.id]
                return cached?.version != entry.version || cached?.avatarHash != entry.avatarHash
            }

            if !needsDetail.isEmpty {
                // A failed batch is retried on the next refresh. Keep last good
                // versions for active records and continue through other pages.
                if let roles = try? await client.roles(ids: needsDetail.map(\.id)) {
                    try Task.checkCancellation()
                    let expected = Dictionary(uniqueKeysWithValues: needsDetail.map { ($0.id, $0) })
                    for role in roles {
                        guard let entry = expected[role.companion.id],
                              role.companion.status == "published",
                              role.version == entry.version, role.avatarHash == entry.avatarHash
                        else { continue }
                        // If the replacement image fails, retain the last
                        // verified version of this role, including its avatar.
                        if current.records[entry.id] != nil,
                           role.avatarHash != current.records[entry.id]?.avatarHash,
                           !(await prepareAvatar(for: role, using: client)) { continue }
                        current.records[entry.id] = role
                        if let hash = role.avatarHash { current.avatarFiles[hash] = avatarFile(hash: hash) }
                    }
                    try persist(current)
                    await onUpdate(current)
                }
            }

            let missingAvatars = entries.compactMap { current.records[$0.id] }.filter {
                $0.avatarHash != nil && avatarFile(hash: $0.avatarHash) == nil
            }
            if !missingAvatars.isEmpty {
                var hashes: Set<String> = []
                let unique = missingAvatars.filter { $0.avatarHash.map { hashes.insert($0).inserted } == true }
                let concurrency = 4
                for offset in stride(from: 0, to: unique.count, by: concurrency) {
                    try Task.checkCancellation()
                    let batch = unique[offset ..< min(offset + concurrency, unique.count)]
                    await withTaskGroup(of: Void.self) { group in
                        for role in batch {
                            group.addTask { _ = await self.prepareAvatar(for: role, using: client) }
                        }
                    }
                    for role in batch {
                        if let hash = role.avatarHash { current.avatarFiles[hash] = avatarFile(hash: hash) }
                    }
                    await onUpdate(current)
                }
            }
        }
    }

    private func prepareAvatar(for role: CompanionCatalogRole, using client: CompanionCatalogClient) async -> Bool {
        guard let hash = role.avatarHash else { return true }
        if avatarFile(hash: hash) != nil { return true }
        guard Self.isSHA256(hash), let url = URL(string: role.companion.avatarURL) else { return false }
        do {
            let data = try await client.avatar(at: url)
            try Task.checkCancellation()
            guard digest(data) == hash else { return false }
            try FileManager.default.createDirectory(at: avatarsDirectory, withIntermediateDirectories: true)
            try data.write(to: avatarsDirectory.appendingPathComponent(hash), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func persist(_ snapshot: CompanionCatalogSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: indexURL, options: .atomic)
        let referenced = Set(snapshot.records.values.compactMap(\.avatarHash))
        if let files = try? FileManager.default.contentsOfDirectory(at: avatarsDirectory, includingPropertiesForKeys: nil) {
            for file in files where Self.isSHA256(file.lastPathComponent) && !referenced.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func isValid(_ entries: [CompanionCatalogEntry]) -> Bool {
        var ids: Set<String> = []
        return entries.allSatisfy {
            !$0.id.isEmpty && $0.id.utf8.count <= 128 && !$0.version.isEmpty &&
                ($0.avatarHash.map(Self.isSHA256) ?? true) && ids.insert($0.id).inserted
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
