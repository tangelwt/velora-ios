import Foundation

public final class ProactiveService: Sendable {
    private let baseURL: URL

    public init(baseURL: URL = GatewayBaseURL.current) {
        self.baseURL = baseURL
    }

    public func registerDevice(userId: String, apnsToken: String, timezone: String, tier: String, energyBalance: Int? = nil) async throws {
        var body: [String: Any] = [
            "user_id": userId,
            "apns_token": apnsToken,
            "timezone": timezone,
            "tier": tier,
            "apns_env": isProduction ? "production" : "sandbox"
        ]
        if let energyBalance { body["energy_balance"] = energyBalance }
        try await post(path: "v1/device/register", body: body)
    }

    public func syncCompanions(userId: String, companions: [[String: String]]) async throws {
        let body: [String: Any] = [
            "user_id": userId,
            "companions": companions
        ]
        try await post(path: "v1/companions/sync", body: body)
    }

    /// Stores a companion avatar on the server; returns its public URL —
    /// the reference other users' devices (public pool) and account restore
    /// can actually load, unlike local file paths. `replacingURL` (the avatar
    /// this one supersedes) is deleted server-side so stale files don't pile
    /// up (owner request 2026-07-19).
    public func uploadAvatar(imageB64: String, replacingURL: String? = nil) async throws -> String {
        struct UploadResponse: Codable {
            struct Payload: Codable { let url: String? }
            let code: Int?
            let data: Payload?
        }
        var body: [String: Any] = ["image_b64": imageB64]
        if let replacingURL, !replacingURL.isEmpty { body["delete_url"] = replacingURL }
        let data = try await postData(path: "v1/avatars/upload", body: body)
        let decoded = try JSONDecoder().decode(UploadResponse.self, from: data)
        guard let url = decoded.data?.url, !url.isEmpty else {
            throw ProactiveError.serverError(0)
        }
        return url
    }

    public func configureProactive(companionId: String, userId: String, enabled: Bool, style: String = "balanced") async throws {
        let body: [String: Any] = [
            "companion_id": companionId,
            "user_id": userId,
            "enabled": enabled,
            "style": style
        ]
        try await post(path: "v1/proactive/config", body: body)
    }

    public func fetchProactiveMessages(userId: String, companionId: String, since: String? = nil) async throws -> [ProactiveMessage] {
        var body: [String: String] = [
            "user_id": userId,
            "companion_id": companionId
        ]
        if let since { body["since"] = since }

        let data = try await postData(path: "v1/proactive/messages", body: body)
        let response = try JSONDecoder().decode(ProactiveMessagesResponse.self, from: data)
        return response.data?.messages ?? []
    }

    public func syncChatMessages(userId: String, companionId: String, messages: [[String: String]]) async throws {
        let body: [String: Any] = [
            "user_id": userId,
            "companion_id": companionId,
            "messages": messages
        ]
        try await post(path: "v1/chat/sync", body: body)
    }

    // MARK: - Auth

    public func linkAppleAccount(identityToken: String, displayName: String?, email: String?) async throws {
        var body: [String: String] = [
            "identity_token": identityToken
        ]
        if let displayName { body["display_name"] = displayName }
        if let email { body["email"] = email }
        try await post(path: "v1/auth/link", body: body)
    }

    /// Permanently wipes every server-side row for this user id
    /// (App Store Guideline 5.1.1(v) account deletion).
    public func deleteAccount(userId: String) async throws {
        try await post(path: "v1/auth/delete", body: ["user_id": userId])
        BackendSession.shared.clearCredentials()
    }

    /// Deletes one companion's server backup so it does not resurrect on the
    /// next account restore. Public characters are delisted (kept for
    /// existing adopters) rather than hard-deleted.
    public func deleteCompanion(userId: String, companionId: String) async throws {
        try await post(path: "v1/companions/delete", body: [
            "user_id": userId,
            "companion_id": companionId
        ])
    }

    public func restoreAccount() async throws -> RestoreResult {
        let data = try await postData(path: "v1/auth/restore", body: [:])
        return try JSONDecoder().decode(RestoreResult.self, from: data)
    }

    public func setProfileName(_ displayName: String) async throws {
        try await post(path: "v1/profile/name", body: ["display_name": displayName])
    }

    /// This device's own companions + memories + favorites + profile avatar by
    /// device id — no Apple login required (the device id is Keychain-stable
    /// across reinstall). Used at launch so a reinstall silently restores the
    /// user's created characters, favorites and me-page avatar.
    public func fetchMyData(deviceId: String) async throws -> RestoreResult {
        let data = try await postData(path: "v1/companions/mine", body: ["user_id": deviceId])
        return try JSONDecoder().decode(RestoreResult.self, from: data)
    }

    /// Saves this device's me-page profile avatar URL so a reinstall can
    /// restore it (owner 2026-07-19).
    public func setProfileAvatar(userId: String, avatarURL: String) async throws {
        try await post(path: "v1/profile/avatar", body: ["user_id": userId, "avatar_url": avatarURL])
    }

    // MARK: - Memories

    public func syncMemories(userId: String, companionId: String, memories: [[String: String]]) async throws {
        let body: [String: Any] = [
            "user_id": userId,
            "companion_id": companionId,
            "memories": memories
        ]
        try await post(path: "v1/memories/sync", body: body)
    }

    public func deleteMemory(userId: String, companionId: String, memoryId: String) async throws {
        let body: [String: String] = [
            "user_id": userId,
            "companion_id": companionId,
            "memory_id": memoryId
        ]
        try await post(path: "v1/memories/delete", body: body)
    }

    public func fetchMemories(userId: String, companionId: String) async throws -> [ServerMemory] {
        let body: [String: String] = [
            "user_id": userId,
            "companion_id": companionId
        ]
        let data = try await postData(path: "v1/memories/fetch", body: body)
        let response = try JSONDecoder().decode(MemoriesResponse.self, from: data)
        return response.data?.memories ?? []
    }

    // MARK: - Companion stats (social-proof counters, owner request 2026-07-17)

    public func setCompanionLiked(userId: String, companionId: String, liked: Bool) async throws {
        let body: [String: Any] = [
            "user_id": userId,
            "companion_id": companionId,
            "liked": liked
        ]
        try await post(path: "v1/companions/like", body: body)
    }

    public func reportCompanionUsed(userId: String, companionId: String) async throws {
        let body: [String: String] = [
            "user_id": userId,
            "companion_id": companionId
        ]
        try await post(path: "v1/companions/used", body: body)
    }

    public func fetchCompanionStats() async throws -> [CompanionStat] {
        let url = baseURL.appendingPathComponent("v1/companions/stats")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        BackendAuth.attach(to: &request)
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ProactiveError.serverError((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        let decoded = try JSONDecoder().decode(CompanionStatsResponse.self, from: data)
        return decoded.stats ?? []
    }

    private var isProduction: Bool {
        #if DEBUG
        return false
        #else
        return true
        #endif
    }

    /// App-level notifications master switch — muted users are skipped by
    /// the server's proactive scheduler.
    public func setPushMuted(userId: String, muted: Bool) async throws {
        try await post(path: "v1/push/mute", body: ["user_id": userId, "muted": muted])
    }

    @discardableResult
    private func post(path: String, body: [String: Any]) async throws -> Data {
        try await postData(path: path, body: body)
    }

    private func postData(path: String, body: [String: Any]) async throws -> Data {
        let url = baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        BackendAuth.attach(to: &request)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let http = response as? HTTPURLResponse
            throw ProactiveError.serverError(http?.statusCode ?? 0)
        }
        return data
    }
}

public enum ProactiveError: Error, LocalizedError {
    case serverError(Int)

    public var errorDescription: String? {
        switch self {
        case .serverError(let code): return "Server error: \(code)"
        }
    }
}

public struct ProactiveMessage: Codable, Sendable {
    public let id: String
    public let content: String
    public let media_type: String?
    public let sent_at: String
    public let delivered: Bool?
    public let read_at: String?
}

private struct ProactiveMessagesResponse: Codable {
    let code: Int?
    let data: ProactiveMessagesData?
}

private struct ProactiveMessagesData: Codable {
    let messages: [ProactiveMessage]?
}

public struct RestoreResult: Codable, Sendable {
    public let code: Int?
    public let data: RestoreData?
}

public struct RestoreData: Codable, Sendable {
    public let restored: Bool?
    public let companions: [RestoredCompanion]?
    public let memories: [ServerMemory]?
    public let favorites: [String]?
    public let profile_avatar_url: String?
}

public struct RestoredCompanion: Codable, Sendable {
    public let id: String
    public let name: String
    public let personality: String?
    public let voice_id: String?
    public let avatar_url: String?
    public let visibility: String?
    public let proactive_enabled: Bool?
    public let proactive_style: String?
}

public struct ServerMemory: Codable, Sendable {
    public let id: String
    public let companion_id: String
    public let text: String
    public let source: String?
    public let created_at: String?
    public let updated_at: String?
}

private struct MemoriesResponse: Codable {
    let code: Int?
    let data: MemoriesData?
}

public struct CompanionStat: Codable, Sendable {
    public let companion_id: String
    public let likes: Int
    public let users: Int

    public init(companion_id: String, likes: Int, users: Int) {
        self.companion_id = companion_id
        self.likes = likes
        self.users = users
    }
}

private struct CompanionStatsResponse: Codable {
    let code: Int?
    let stats: [CompanionStat]?
}

private struct MemoriesData: Codable {
    let memories: [ServerMemory]?
}
