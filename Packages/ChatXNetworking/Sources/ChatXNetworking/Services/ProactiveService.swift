import Foundation

public final class ProactiveService: Sendable {
    private let baseURL: URL
    private let authorizationHeader: @Sendable () -> String?
    private let performRequest: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(baseURL: URL = GatewayBaseURL.current) {
        self.baseURL = baseURL
        self.authorizationHeader = { BackendAuth.authorizationHeader }
        self.performRequest = { try await URLSession.shared.data(for: $0) }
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

    /// A nil response identifies a deployed gateway without the V2 route.
    public func preferences(expectedAccount: String? = nil) async throws -> ProactivePreferences? {
        do {
            return try await readPreferences(expectedAccount: expectedAccount)
        } catch ProactiveError.serverError(404) {
            return nil
        }
    }

    public func updatePreferences(_ action: ProactivePreferenceAction, expectedAccount: String? = nil) async throws -> ProactivePreferences {
        try await readPreferences(body: action.body, expectedAccount: expectedAccount)
    }

    /// Single account-level "she messages you first" switch (owner
    /// 2026-12-25): GET/PUT /v2/me/proactive with {"enabled": Bool}.
    /// Tolerates both a bare payload and the gateway's {code, data}
    /// envelope so the client does not depend on which shape ships.
    public func meProactiveEnabled(expectedAccount: String? = nil) async throws -> Bool {
        let data = try await requestData(
            path: "v2/me/proactive", body: nil, requiresAuthorization: true, expectedAccount: expectedAccount
        )
        return try Self.decodeMeProactiveEnabled(data)
    }

    @discardableResult
    public func setMeProactiveEnabled(_ enabled: Bool, expectedAccount: String? = nil) async throws -> Bool {
        let data = try await requestData(
            path: "v2/me/proactive", body: ["enabled": enabled],
            requiresAuthorization: true, expectedAccount: expectedAccount, method: "PUT"
        )
        return try Self.decodeMeProactiveEnabled(data)
    }

    private static func decodeMeProactiveEnabled(_ data: Data) throws -> Bool {
        struct Payload: Decodable { let enabled: Bool? }
        struct Envelope: Decodable { let code: Int?; let data: Payload? }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
           envelope.code != nil || envelope.data != nil {
            guard envelope.code == nil || envelope.code == 0 else {
                throw ProactiveError.serverError(envelope.code ?? 0)
            }
            if let enabled = envelope.data?.enabled { return enabled }
        }
        if let payload = try? JSONDecoder().decode(Payload.self, from: data),
           let enabled = payload.enabled {
            return enabled
        }
        throw ProactiveError.serverError(0)
    }

    private func readPreferences(body: [String: Any]? = nil, expectedAccount: String? = nil) async throws -> ProactivePreferences {
        let data = try await requestData(
            path: "v2/proactive/preferences", body: body, requiresAuthorization: true, expectedAccount: expectedAccount
        )
        let response = try JSONDecoder().decode(ProactivePreferencesResponse.self, from: data)
        guard response.code == 0, let preferences = response.data else {
            throw ProactiveError.serverError(response.code)
        }
        return preferences
    }

    public func registerDevice(userId: String, apnsToken: String, timezone: String, tier: String, energyBalance: Int? = nil, expectedAccount: String? = nil) async throws {
        var body: [String: Any] = [
            "user_id": userId,
            "apns_token": apnsToken,
            "space_prefetch": true,
            "timezone": timezone,
            "tier": tier,
            "apns_env": isProduction ? "production" : "sandbox"
        ]
        if let energyBalance { body["energy_balance"] = energyBalance }
        try await acknowledged("v1/device/register", body: body, expectedAccount: expectedAccount)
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
        try await uploadAvatarWithAssetID(imageB64: imageB64, replacingURL: replacingURL).url
    }

    /// Same upload, also returning the stable server asset ID
    /// (`data.reference_asset_id`) so callers can save it on the
    /// companion profile instead of deriving an ID from the URL
    /// filename later.
    public func uploadAvatarWithAssetID(imageB64: String, replacingURL: String? = nil) async throws -> (url: String, assetID: String?) {
        struct UploadResponse: Codable {
            struct Payload: Codable {
                let url: String?
                let asset_id: String?
                let reference_asset_id: String?
            }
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
        return (url: url, assetID: decoded.data?.reference_asset_id ?? decoded.data?.asset_id)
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

    public func fetchProactiveMessages(userId: String, companionId: String, since: String? = nil, expectedAccount: String? = nil) async throws -> [ProactiveMessage] {
        var body: [String: String] = [
            "user_id": userId,
            "companion_id": companionId
        ]
        if let since { body["since"] = since }

        let data = try await requestData(path: "v1/proactive/messages", body: body, expectedAccount: expectedAccount)
        let response = try JSONDecoder().decode(ProactiveMessagesResponse.self, from: data)
        if let code = response.code, code != 0 { throw ProactiveError.serverError(code) }
        return response.data?.messages ?? []
    }

    public func syncChatMessages(userId: String, companionId: String, messages: [[String: String]]) async throws {
        let body: [String: Any] = [
            "user_id": userId,
            "companion_id": companionId,
            "messages": messages
        ]
        try await acknowledged("v1/chat/sync", body: body, expectedAccount: userId)
    }

    // MARK: - Auth

    /// Signs in with Apple: creates or resumes the real account and
    /// maps this device's Apple transaction identity (signed-out
    /// subscription, free-chat counting) onto it. The response MUST be
    /// adopted by the caller — it carries the only session for the
    /// real account plus the complete profile. Discarding it stranded
    /// the wallet on the old identity (owner bug 2026-12-25).
    @discardableResult
    public func linkAppleAccount(identityToken: String, displayName: String?, email: String?, deviceID: String? = nil) async throws -> AppleLinkResult {
        var body: [String: Any] = [
            "identity_token": identityToken,
            "guest_credential_supported": true
        ]
        if let displayName { body["display_name"] = displayName }
        if let email { body["email"] = email }
        let installationID = deviceID ?? BackendCredentialStore.installationID
            ?? BackendCredentialStore.sessionInstallationID
        if let installationID, !installationID.isEmpty {
            body["installation_id"] = installationID
        }
        if let identity = await AppleTransactionIdentity.current() {
            body["app_transaction_id"] = identity.appTransactionID
            body["signed_app_transaction"] = identity.signedAppTransaction
        }
        let data = try await postData(path: "v1/auth/link", body: body)
        let decoded = try JSONDecoder().decode(AppleLinkEnvelope.self, from: data)
        guard decoded.code == 0, let result = decoded.data else {
            throw ProactiveError.serverError(decoded.code)
        }
        return result
    }

    /// Permanently wipes every server-side row for this user id
    /// (App Store Guideline 5.1.1(v) account deletion).
    public func deleteAccount(_ target: AccountDeletionTarget) async throws {
        // The gateway deletes the owner of the bearer. Bind the actual request
        // to the checked snapshot, even if the active session changes in flight.
        let header = try target.authorization(for: BackendCredentialStore.chatCredential)
        try await acknowledged("v1/auth/delete", body: ["user_id": target.userID],
                               expectedAccount: target.userID, pinnedAuthorization: header)
        // The caller clears the matching session only after a positive receipt.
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

    /// The signed-in account's own companions + memories + favorites +
    /// profile avatar. Account-only: signed out there is no server
    /// data to restore (guest-local assets live on device).
    public func fetchMyData(accountId: String) async throws -> RestoreResult {
        let data = try await postData(path: "v1/companions/mine", body: ["user_id": accountId])
        return try JSONDecoder().decode(RestoreResult.self, from: data)
    }

    /// Saves this device's me-page profile avatar URL so a reinstall can
    /// restore it (owner 2026-07-19).
    public func setProfileAvatar(userId: String, avatarURL: String) async throws {
        try await post(path: "v1/profile/avatar", body: ["user_id": userId, "avatar_url": avatarURL])
    }

    // MARK: - Memories

    public func syncMemories(userId: String, companionId: String, memories: [[String: String]], expectedAccount: String? = nil) async throws {
        for offset in stride(from: 0, to: memories.count, by: 200) {
            let batch = Array(memories[offset..<min(offset + 200, memories.count)])
            let body: [String: Any] = ["user_id": userId, "companion_id": companionId, "memories": batch]
            try await acknowledged("v1/memories/sync", body: body, expectedAccount: expectedAccount)
        }
    }

    public func deleteMemory(userId: String, companionId: String, memoryId: String, expectedAccount: String? = nil) async throws {
        let body: [String: String] = [
            "user_id": userId,
            "companion_id": companionId,
            "memory_id": memoryId
        ]
        try await acknowledged("v1/memories/delete", body: body, expectedAccount: expectedAccount)
    }

    public func fetchMemories(userId: String, companionId: String, expectedAccount: String? = nil) async throws -> [ServerMemory] {
        try await fetchMemorySnapshot(userId: userId, companionId: companionId, expectedAccount: expectedAccount).rows
    }

    public func fetchMemorySnapshot(userId: String, companionId: String,
                                    expectedAccount: String? = nil) async throws -> (rows: [ServerMemory], complete: Bool) {
        var complete = true
        var result: [ServerMemory] = []
        var ids = Set<UUID>()
        var cursors = Set<String>()
        var cursor: String?
        repeat {
            var body: [String: Any] = ["user_id": userId, "companion_id": companionId, "paginate": true]
            if let cursor { body["cursor"] = cursor }
            let data = try await requestData(path: "v1/memories/fetch", body: body,
                                             requiresAuthorization: true, expectedAccount: expectedAccount)
            let response = try JSONDecoder().decode(MemoriesResponse.self, from: data)
            guard response.code == 0, let snapshot = response.data, let rows = snapshot.memories else {
                throw ProactiveError.serverError(response.code ?? -1)
            }
            for row in rows {
                guard row.companion_id == companionId, let id = UUID(uuidString: row.id),
                      ids.insert(id).inserted else { throw ProactiveError.serverError(-1) }
            }
            result.append(contentsOf: rows)
            if snapshot.has_more == nil { complete = false }
            if snapshot.has_more == true {
                guard !rows.isEmpty, let next = snapshot.next_cursor, !next.isEmpty,
                      cursors.insert(next).inserted else { throw ProactiveError.serverError(-1) }
                cursor = next
            } else {
                guard snapshot.next_cursor == nil, snapshot.total == nil || snapshot.total == result.count
                else { throw ProactiveError.serverError(-1) }
                cursor = nil
            }
        } while cursor != nil
        return (result, complete)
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
    public func setPushMuted(userId: String, muted: Bool, expectedAccount: String? = nil) async throws {
        try await acknowledged("v1/push/mute", body: ["user_id": userId, "muted": muted], expectedAccount: expectedAccount)
    }

    private func acknowledged(
        _ path: String, body: [String: Any], expectedAccount: String?, pinnedAuthorization: String? = nil
    ) async throws {
        struct Receipt: Decodable { let code: Int }
        let data = try await requestData(path: path, body: body, requiresAuthorization: true,
                                         expectedAccount: expectedAccount, pinnedAuthorization: pinnedAuthorization)
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.code == 0 else { throw ProactiveError.serverError(receipt.code) }
    }

    @discardableResult
    private func post(path: String, body: [String: Any]) async throws -> Data {
        try await postData(path: path, body: body)
    }

    private func postData(path: String, body: [String: Any]) async throws -> Data {
        try await requestData(path: path, body: body)
    }

    private func requestData(
        path: String, body: [String: Any]?, requiresAuthorization: Bool = false, expectedAccount: String? = nil,
        method: String? = nil, pinnedAuthorization: String? = nil
    ) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        let header = pinnedAuthorization ?? authorizationHeader()
        if (requiresAuthorization || expectedAccount != nil) && header == nil { throw ProactiveError.serverError(401) }
        request.setValue(header, forHTTPHeaderField: "Authorization")
        request.setValue(expectedAccount, forHTTPHeaderField: "X-Velora-Expected-Account")
        request.httpMethod = method ?? (body == nil ? "GET" : "POST")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        request.timeoutInterval = 15

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let http = response as? HTTPURLResponse
            throw ProactiveError.serverError(http?.statusCode ?? 0)
        }
        return data
    }
}

public struct ProactivePreferences: Decodable, Sendable, Equatable {
    public enum Status: String, Decodable, Sendable {
        case unconfigured, enabled, disabled
    }

    public let status: Status
    public let companionID: String?
    public let companionName: String?
    public let disabledCompanionIDs: [String]
    public let eligible: Bool
    public let deviceRegistered: Bool
    public let notificationsMuted: Bool
    private let enabledCompanionRecords: [ProactiveCompanionSummary]?
    private let inboxCompanionRecords: [ProactiveCompanionSummary]?
    private let mobileAlertsPreference: Bool?

    public var supportsMultipleCompanions: Bool { enabledCompanionRecords != nil }
    public var masterIsOn: Bool { supportsMultipleCompanions ? status != .disabled : status == .enabled }
    public var mobileAlertsEnabled: Bool { mobileAlertsPreference ?? false }

    public var enabledCompanions: [ProactiveCompanionSummary] {
        if let enabledCompanionRecords { return enabledCompanionRecords }
        return status == .enabled ? fallbackCompanion : []
    }

    public var inboxCompanions: [ProactiveCompanionSummary] { inboxCompanionRecords ?? fallbackCompanion }

    public func isEnabled(for companionID: String) -> Bool {
        !disabledCompanionIDs.contains(companionID) && enabledCompanions.contains { $0.id == companionID }
    }

    /// In-app eligibility is independent of APNs authorization. The gateway
    /// remains authoritative for Pro / trial status, scheduling and quotas.
    public func acceptsCompletedTurn(for id: String, legacyOptOut: Bool) -> Bool {
        supportsMultipleCompanions && eligible && masterIsOn &&
            !legacyOptOut && !disabledCompanionIDs.contains(id)
    }

    public func canOfferMobileAlerts(for id: String) -> Bool {
        acceptsCompletedTurn(for: id, legacyOptOut: false) && isEnabled(for: id)
            && !notificationsMuted && !mobileAlertsEnabled
    }

    private var fallbackCompanion: [ProactiveCompanionSummary] {
        guard let companionID else { return [] }
        return [ProactiveCompanionSummary(id: companionID, name: companionName, lastMessageAt: nil)]
    }

    enum CodingKeys: String, CodingKey {
        case status, eligible
        case companionID = "companion_id"
        case companionName = "companion_name"
        case disabledCompanionIDs = "disabled_companion_ids"
        case deviceRegistered = "device_registered"
        case notificationsMuted = "notifications_muted"
        case enabledCompanionRecords = "enabled_companions"
        case inboxCompanionRecords = "inbox_companions"
        case mobileAlertsPreference = "mobile_alerts_enabled"
    }
}

public struct ProactiveCompanionSummary: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String?
    public let lastMessageAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name
        case lastMessageAt = "last_message_at"
    }
}

public struct ProactiveCompanion: Codable, Sendable {
    public let id: String
    public let name: String
    public let personality: String
    public let voiceID: String
    public let avatarURL: String?
    public let visibility: String?

    public init(id: String, name: String, personality: String, voiceID: String, avatarURL: String? = nil, visibility: String? = nil) {
        self.id = id
        self.name = name
        self.personality = personality
        self.voiceID = voiceID
        self.avatarURL = avatarURL
        self.visibility = visibility
    }

    fileprivate var body: [String: String] {
        var fields = ["id": id, "name": name, "personality": personality, "voice_id": voiceID]
        fields["avatar_url"] = avatarURL
        fields["visibility"] = visibility
        return fields
    }
}

public struct ProactiveCompletedTurn: Codable, Sendable {
    public let id: UUID
    public let replyToMessageID: String?
    private let userText: String?
    private let assistantText: String?
    private let receiptOnly: Bool?
    private let completedAt: Date?

    public init(id: UUID, userText: String?, assistantText: String?, replyToMessageID: String? = nil, receiptOnly: Bool? = nil, completedAt: Date? = nil) {
        self.id = id
        self.replyToMessageID = replyToMessageID.flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        self.receiptOnly = receiptOnly
        self.completedAt = completedAt
        self.userText = receiptOnly == true ? nil : Self.excerpt(userText)
        self.assistantText = receiptOnly == true ? nil : Self.excerpt(assistantText)
    }

    public func withoutExcerpts(receiptOnly: Bool? = nil) -> Self {
        Self(id: id, userText: nil, assistantText: nil, replyToMessageID: replyToMessageID,
             receiptOnly: self.receiptOnly == true || receiptOnly == true ? true : nil, completedAt: completedAt)
    }

    public func withCompletedAt(_ date: Date) -> Self {
        Self(id: id, userText: userText, assistantText: assistantText, replyToMessageID: replyToMessageID,
             receiptOnly: receiptOnly, completedAt: date)
    }

    fileprivate var body: [String: Any] {
        var fields: [String: Any] = ["id": id.uuidString.lowercased()]
        fields["user_text"] = userText
        fields["assistant_text"] = assistantText
        fields["reply_to_message_id"] = replyToMessageID
        fields["receipt_only"] = receiptOnly
        fields["completed_at"] = completedAt?.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return fields
    }

    private static func excerpt(_ text: String?) -> String? {
        guard let text else { return nil }
        let prose = text.replacingOccurrences(
            of: #"(?i)\b(?:[a-z][a-z0-9+.-]*://|www\.|data:|mailto:)\S+"#, with: " ", options: .regularExpression
        ).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var byteCount = 0
        let bounded = prose.prefix { character in
            byteCount += String(character).utf8.count
            return byteCount <= 240
        }
        return bounded.isEmpty ? nil : String(bounded)
    }
}

public enum ProactivePreferenceAction: Sendable {
    case enable(ProactiveCompanion, style: String? = nil)
    case chat(ProactiveCompanion, timezone: String, turn: ProactiveCompletedTurn)
    case disable
    case disableRole(String)
    case resume
    case setMobileAlerts(Bool)

    fileprivate var body: [String: Any] {
        switch self {
        case let .enable(companion, style):
            var fields: [String: Any] = ["action": "enable", "companion": companion.body]
            fields["style"] = style
            return fields
        case let .chat(companion, timezone, turn):
            return ["action": "chat", "companion": companion.body, "timezone": timezone, "turn": turn.body]
        case .disable:
            return ["action": "disable"]
        case .disableRole(let id):
            return ["action": "disable_role", "companion_id": id]
        case .resume:
            return ["action": "resume"]
        case .setMobileAlerts(let enabled):
            return ["action": "set_mobile_alerts", "enabled": enabled]
        }
    }
}

private struct ProactivePreferencesResponse: Decodable {
    let code: Int
    let data: ProactivePreferences?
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
    public let sent_at: String
    public let delivered: Bool?
    public let read_at: String?

    /// Optional metadata from the proactive scheduler. Older gateways and
    /// messages continue to decode as ordinary proactive messages.
    public let story_id: String?
    public let story_event: String?

    public var canonicalID: String { id.lowercased() }
}

public struct ProactivePushPayload: Sendable {
    public let companionID: String
    public let messageID: String?
    public let content: String?
    public let recipientID: String?

    public init?(_ userInfo: [AnyHashable: Any]) {
        guard let payload = userInfo["velora"] as? [String: Any],
              let companionID = payload["companion_id"] as? String, !companionID.isEmpty else { return nil }
        let content = (payload["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let messageID = (payload["message_id"] as? String).flatMap { $0.isEmpty ? nil : $0.lowercased() }
        guard messageID != nil || content != nil else { return nil }
        self.companionID = companionID
        self.content = content
        self.messageID = messageID
        self.recipientID = payload["user_id"] as? String
    }
}

public struct ProactiveMessageIdentity: Codable, Equatable, Sendable {
    public let id: String?
    public let content: String
    public let date: Date

    public init(id: String?, content: String, date: Date) {
        self.id = id
        self.content = content
        self.date = date
    }

    public func matches(_ other: Self) -> Bool {
        if let id, let otherID = other.id { return id == otherID }
        return content == other.content && abs(date.timeIntervalSince(other.date)) < 12 * 3_600
    }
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
    public let created_companions: [CreatedCompanionRecord]?
    public let memories: [ServerMemory]?
    public let favorites: [String]?
    public let chat_messages: [ServerChatMessage]?
    public let profile_avatar_url: String?
    public let display_name: String?
}

public struct CreatedCompanionRecord: Codable, Sendable {
    public let id: String
    public let source_id: String?
    public let status: String?
}

public struct ServerChatMessage: Codable, Sendable {
    public let id: String
    public let companion_id: String
    public let role: String
    public let content: String
    public let media_type: String?
    public let created_at: String?
}

public struct RestoredCompanion: Codable, Sendable {
    public let id: String
    // Optional: seed avatar overrides carry no name, and a non-optional
    // decode failed the whole restore (favorites/created/memories never
    // appeared after Apple sign-in, owner bug 2026-12-25).
    public let name: String?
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
    let has_more: Bool?
    let next_cursor: String?
    let total: Int?
}



/// `POST /v1/auth/link` payload: the session this device must use from
/// now on, plus the account snapshot for immediate UI refresh.
public struct AppleLinkResult: Decodable, Sendable {
    public let sessionToken: String?
    public let userId: String
    public let installationId: String?
    public let outcome: String?
    public let accountSwitched: Bool?
    public let mergedFromUserId: String?
    public let tier: String?
    public let energyBalance: Int?
    public let trialExpiresAt: String?
    // Complete profile on the real account (2026-12-25): sign-in must
    // refresh companions/created/memories/favorites/chat immediately,
    // not leave the guest shell's empty lists on screen.
    public let companions: [RestoredCompanion]?
    public let createdCompanions: [CreatedCompanionRecord]?
    public let memories: [ServerMemory]?
    public let favorites: [String]?
    public let chatMessages: [ServerChatMessage]?
    public let profileAvatarUrl: String?
    public let displayName: String?

    enum CodingKeys: String, CodingKey {
        case sessionToken = "session_token"
        case userId = "user_id"
        case installationId = "installation_id"
        case outcome
        case accountSwitched = "account_switched"
        case mergedFromUserId = "merged_from_user_id"
        case tier
        case energyBalance = "energy_balance"
        case trialExpiresAt = "trial_expires_at"
        case companions
        case createdCompanions = "created_companions"
        case memories
        case favorites
        case chatMessages = "chat_messages"
        case profileAvatarUrl = "profile_avatar_url"
        case displayName = "display_name"
    }

    public var restoreData: RestoreData {
        RestoreData(
            restored: true,
            companions: companions,
            created_companions: createdCompanions,
            memories: memories,
            favorites: favorites,
            chat_messages: chatMessages,
            profile_avatar_url: profileAvatarUrl,
            display_name: displayName
        )
    }
}

struct AppleLinkEnvelope: Decodable {
    let code: Int
    let data: AppleLinkResult?
}
