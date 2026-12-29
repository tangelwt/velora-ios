import UIKit
import UserNotifications
import Security
import Observation
import ChatXCore
import ChatXNetworking
import ChatXIAP

final class PushNotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = PushNotificationManager()

    private let proactiveService = ProactiveService()
    @MainActor private var deviceToken: String?
    @MainActor private var serverRegistration: DeviceRegistration?
    @MainActor private var registrationInFlight: DeviceRegistration?

    private struct DeviceRegistration: Equatable {
        let account: String
        let token: String
        let timezone: String
        let tier: String
    }

    private static let userIdKey = "velora.device.userId"
    private static let keychainService = "black.velora.app.device"
    private static let keychainAccount = "device_user_id"

    /// Stable per-device installation id, stored in the KEYCHAIN so it
    /// survives an uninstall/reinstall on the same device. It identifies
    /// the installation to the backend (session mapping, push routing)
    /// — it is NOT a user identity: signed out the app is guest-local
    /// on device, and the only server account is the Apple-linked one
    /// (owner decision 2026-12-25).
    static var userId: String {
        if let fromKeychain = keychainDeviceId(), !fromKeychain.isEmpty {
            return fromKeychain
        }
        // Migrate a pre-Keychain install's id so existing data stays linked —
        // never mint a new one when the old one is still recoverable.
        if let fromDefaults = UserDefaults.standard.string(forKey: userIdKey), !fromDefaults.isEmpty {
            saveKeychainDeviceId(fromDefaults)
            return fromDefaults
        }
        let newId = UUID().uuidString
        saveKeychainDeviceId(newId)
        UserDefaults.standard.set(newId, forKey: userIdKey)  // mirror, for debugging
        return newId
    }

    /// Account deletion only: drop the stable device id (Keychain +
    /// UserDefaults mirror) so the next launch mints a brand-new
    /// identity instead of reconnecting to the deleted account.
    /// Ordinary sign-out must NOT call this.
    static func resetDeviceId() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ] as CFDictionary)
        UserDefaults.standard.removeObject(forKey: userIdKey)
    }

    private static func keychainDeviceId() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let id = String(data: data, encoding: .utf8) else { return nil }
        return id
    }

    private static func saveKeychainDeviceId(_ id: String) {
        guard let data = id.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    @MainActor
    func prepareRemoteNotifications(requestPermission: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        let account = BackendAuth.sessionUserID
        var status = await center.notificationSettings().authorizationStatus
        if requestPermission, status == .notDetermined, PushMasterSwitch.isOn {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            status = await center.notificationSettings().authorizationStatus
        }
        guard account == BackendAuth.sessionUserID else { return }
        ProactivePreferencesStore.shared.updatePermission(status)
        guard status == .authorized || status == .provisional || status == .ephemeral,
              PushMasterSwitch.isOn, account != nil else { return }
        if ProactivePreferencesStore.shared.preferences?.deviceRegistered == false { serverRegistration = nil }
        UIApplication.shared.registerForRemoteNotifications()
        await retryServerRegistrationIfNeeded()
    }

    func configureNotificationHandling() {
        UNUserNotificationCenter.current().delegate = self
    }

    @MainActor
    func didRegisterToken(_ tokenData: Data) {
        let token = tokenData.map { String(format: "%02x", $0) }.joined()
        self.deviceToken = token
        print("[Push] APNs token registered")

        Task {
            await retryServerRegistrationIfNeeded()
        }
    }

    /// A token may arrive before the authenticated gateway session is ready.
    @MainActor
    func retryServerRegistrationIfNeeded() async {
        guard PushMasterSwitch.isOn, let account = BackendAuth.sessionUserID, let token = deviceToken else { return }
        let tier = AppEntitlements.shared.tier.rawValue
        let registration = DeviceRegistration(account: account, token: token, timezone: TimeZone.current.identifier, tier: tier)
        guard registration != serverRegistration, registrationInFlight == nil else { return }
        registrationInFlight = registration
        defer {
            registrationInFlight = nil
            if account != BackendAuth.sessionUserID || token != deviceToken || tier != AppEntitlements.shared.tier.rawValue {
                Task { await retryServerRegistrationIfNeeded() }
            }
        }
        let energyBalance = await currentEnergyBalance()
        guard account == BackendAuth.sessionUserID, tier == AppEntitlements.shared.tier.rawValue, PushMasterSwitch.isOn else { return }
        do {
            try await proactiveService.registerDevice(
                userId: account,
                apnsToken: token,
                timezone: registration.timezone,
                tier: tier,
                energyBalance: energyBalance,
                expectedAccount: account
            )
            guard account == BackendAuth.sessionUserID, token == deviceToken, PushMasterSwitch.isOn else { return }
            serverRegistration = registration
            VeloraAnalytics.proactiveRegistration(succeeded: true)
            await ProactivePreferencesStore.shared.refresh()
        } catch {
            VeloraAnalytics.proactiveRegistration(succeeded: false)
        }
    }

    @MainActor
    func didFailToRegister(_ error: Error) {
        print("[Push] Registration failed: \(error.localizedDescription)")
    }

    /// Fire-and-forget server sync for the Account Settings toggle.
    @MainActor
    func setPushMuted(_ muted: Bool, expectedAccount: String?) async {
        guard let account = expectedAccount, account == BackendAuth.sessionUserID else { return }
        if muted { serverRegistration = nil }
        do {
            try await proactiveService.setPushMuted(userId: account, muted: muted, expectedAccount: account)
            guard account == BackendAuth.sessionUserID else { return }
            await ProactivePreferencesStore.shared.refresh()
        } catch {
            print("[Push] Server mute failed: \(error)")
        }
    }

    @MainActor
    var registeredForCurrentAccount: Bool {
        guard let serverRegistration, let token = deviceToken else { return false }
        return serverRegistration.account == BackendAuth.sessionUserID && serverRegistration.token == token &&
            serverRegistration.tier == AppEntitlements.shared.tier.rawValue
    }

    private func currentEnergyBalance() async -> Int {
        let iap = DependencyContainer.live.iapService
        return await iap.packBalance(for: "coin")
    }

    func syncCompanion(id: String, name: String, personality: String, voiceId: String, avatarUrl: String = "", visibility: String, expectedAccount: String?? = nil) async {
        // Signed out, creations stay on device only — nothing syncs
        // until sign-in merges them into the real account. Async
        // callers bind the sync to the account that started it; the
        // request rides the current session, so a switch in between
        // would upload the previous account's companion under the new
        // identity.
        guard let account = BackendAuth.sessionUserID else { return }
        if let expectedAccount, account != expectedAccount { return }
        do {
            try await proactiveService.syncCompanions(userId: account, companions: [
                [
                    "id": id,
                    "name": name,
                    "personality": personality,
                    "voice_id": voiceId,
                    "avatar_url": avatarUrl,
                    "visibility": visibility
                ]
            ])
        } catch {
            print("[Push] Companion sync failed: \(error)")
        }
    }

    func setProactiveEnabled(_ enabled: Bool, companionId: String, style: String = "balanced") async {
        // Proactive messaging is an account feature; signed out it is
        // skipped entirely (no device registration, no scheduler row).
        guard let account = BackendAuth.sessionUserID else { return }
        do {
            try await proactiveService.configureProactive(
                companionId: companionId,
                userId: account,
                enabled: enabled,
                style: style
            )
        } catch {
            print("[Push] Proactive config failed: \(error)")
        }
    }

    func syncMemories(companionId: String, memories: [[String: String]], expectedAccount: String?? = nil) async {
        guard let account = BackendAuth.sessionUserID else { return }
        if let expectedAccount, account != expectedAccount { return }
        do {
            try await proactiveService.syncMemories(
                userId: account,
                companionId: companionId,
                memories: memories
            )
        } catch {
            print("[Push] Memory sync failed: \(error)")
        }
    }

    func deleteMemory(companionId: String, memoryId: String, expectedAccount: String?? = nil) async {
        guard let account = BackendAuth.sessionUserID else { return }
        if let expectedAccount, account != expectedAccount { return }
        do {
            try await proactiveService.deleteMemory(
                userId: account,
                companionId: companionId,
                memoryId: memoryId
            )
        } catch {
            print("[Push] Memory delete failed: \(error)")
        }
    }

    func fetchMemories(companionId: String) async -> [ServerMemory] {
        guard let account = BackendAuth.sessionUserID else { return [] }
        do {
            return try await proactiveService.fetchMemories(
                userId: account,
                companionId: companionId
            )
        } catch {
            print("[Push] Memory fetch failed: \(error)")
            return []
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if let payload = ProactivePushPayload(notification.request.content.userInfo) {
            Task { @MainActor in ProactiveInbox.shared.receive(payload) }
        }
        // No banner content over the age/consent gates; the push is
        // queued in ProactiveInbox and replayed after both pass.
        if AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed {
            completionHandler([.banner, .sound, .badge])
        } else {
            completionHandler([])
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let payload = ProactivePushPayload(response.notification.request.content.userInfo) {
            Task { @MainActor in ProactiveInbox.shared.receive(payload, opened: true) }
        }
        completionHandler()
    }
}

extension Notification.Name {
    static let didReceiveProactiveMessage = Notification.Name("didReceiveProactiveMessage")
}

@MainActor
@Observable
final class ProactiveInbox {
    static let shared = ProactiveInbox()

    struct Route: Equatable {
        let account: String
        let companionID: String
    }

    private struct Entry: Codable, Equatable, Sendable {
        let identity: ProactiveMessageIdentity
        var storyEvent: String? = nil
    }

    private struct Thread: Codable, Sendable {
        var entries: [Entry] = []
        var deletedAt: Date?
        var since: String?
        var readThrough: Date?
    }

    private struct PendingPush {
        let payload: ProactivePushPayload
        let opened: Bool
    }

    private let service = ProactiveService()
    private var pendingPushes: [PendingPush] = []
    private var requests: Set<String> = []
    private var queuedPushFetches: Set<String> = []
    private(set) var pendingRoute: Route?
    private(set) var revision = 0

    func authenticationChanged() {
        if pendingRoute?.account != BackendAuth.sessionUserID { pendingRoute = nil }
        guard BackendAuth.sessionUserID != nil else { return }
        let pending = pendingPushes
        pendingPushes = []
        for push in pending {
            receive(push.payload, opened: push.opened)
        }
    }

    func receive(_ payload: ProactivePushPayload, opened: Bool = false) {
        // Before the age gate + third-party AI consent: queue only — no
        // fetch, no analytics, no route (batch 3 self-check). Queued
        // pushes replay via authenticationChanged() after the gates.
        guard AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed,
              let account = BackendAuth.sessionUserID else {
            pendingPushes = Array((pendingPushes + [PendingPush(payload: payload, opened: opened)]).suffix(20))
            return
        }
        if let recipient = payload.recipientID, recipient.lowercased() != account.lowercased() { return }

        if !opened { VeloraAnalytics.proactiveForegroundReceipt() }
        Task { await fetch(for: payload.companionID, expectedAccount: account, requestedByPush: true) }
        if opened {
            if FlagshipRole(catalogID: payload.companionID) == .vivienne {
                SharedStoryPilot.shared.updateLine(account: account) { line in
                    line.recordPrompt(at: .now)
                    return nil
                }
            }
            VeloraAnalytics.proactivePushOpened(companionId: payload.companionID)
            pendingRoute = Route(account: account, companionID: payload.companionID)
        }
    }

    func consumeRoute() { pendingRoute = nil }

    func fetch(for companionID: String) async {
        await fetch(for: companionID, expectedAccount: BackendAuth.sessionUserID)
    }

    func sync(_ companions: [ProactiveCompanionSummary], expectedAccount: String?) async {
        guard let account = expectedAccount else { return }
        for companion in companions {
            guard account == BackendAuth.sessionUserID, !Task.isCancelled else { return }
            let thread = load(threadKey(account: account, companionID: companion.id))
            if let latest = companion.lastMessageAt.flatMap(Self.serverDate),
               latest <= max(thread.since.flatMap(Self.serverDate) ?? .distantPast, thread.deletedAt ?? .distantPast) {
                continue
            }
            await fetch(for: companion.id, expectedAccount: account)
        }
    }

    private func fetch(for companionID: String, expectedAccount: String?, requestedByPush: Bool = false) async {
        guard let account = expectedAccount, account == BackendAuth.sessionUserID else { return }
        let key = threadKey(account: account, companionID: companionID)
        guard requests.insert(key).inserted else {
            if requestedByPush { queuedPushFetches.insert(key) }
            return
        }
        defer {
            requests.remove(key)
            if queuedPushFetches.remove(key) != nil {
                Task { await fetch(for: companionID, expectedAccount: account, requestedByPush: true) }
            }
        }
        do {
            var since = load(key).since
            while account == BackendAuth.sessionUserID {
                let messages = try await service.fetchProactiveMessages(
                    userId: account, companionId: companionID, since: since, expectedAccount: account
                )
                guard account == BackendAuth.sessionUserID, let newest = messages.last?.sent_at, newest != since else { return }
                let entries: [Entry] = messages.compactMap { message in
                    guard let date = Self.serverDate(message.sent_at) else { return nil }
                    let identity = ProactiveMessageIdentity(id: message.canonicalID, content: message.content, date: date)
                    let role = FlagshipRole(catalogID: companionID)
                    let storyEvent = role != nil && role?.storyID == message.story_id ? message.story_event : nil
                    return Entry(identity: identity, storyEvent: storyEvent)
                }
                store(entries, account: account, companionID: companionID, since: newest)
                if messages.count < 50 { break }
                since = newest
            }
        } catch {
            // Previously fetched messages remain available on the device.
        }
    }

    private static func serverDate(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    /// Read one thread for both its row and its badge. This path only reads the
    /// supplied account's local cache. It never marks a thread opened or fetches.
    nonisolated static func listPreview(
        _ messages: [FigmaChatMessage], account: String, companionID: String
    ) -> (FigmaChatMessage?, Bool) {
        let thread = readThread(key(account: account, companionID: companionID))
        let unread = thread.entries.last.map { $0.identity.date > (thread.readThrough ?? .distantPast) } ?? false
        return (merged(messages, thread: thread).last, unread)
    }

    func markOpened(_ companionID: String) {
        guard let account = BackendAuth.sessionUserID else { return }
        let key = threadKey(account: account, companionID: companionID)
        var thread = load(key)
        guard let latest = thread.entries.last?.identity.date, latest > (thread.readThrough ?? .distantPast) else { return }
        thread.readThrough = latest
        persist(thread, key: key)
    }

    func recentReplyTarget(_ messageID: String, for companionID: String, now: Date = .now) -> String? {
        guard let account = BackendAuth.sessionUserID,
              let latest = load(threadKey(account: account, companionID: companionID)).entries.last?.identity,
              latest.id == messageID, latest.date <= now, now.timeIntervalSince(latest.date) <= 72 * 3_600 else { return nil }
        return latest.id
    }

    func merge(_ messages: [FigmaChatMessage], for companionID: String) -> [FigmaChatMessage] {
        _ = revision
        let thread = BackendAuth.sessionUserID.map { load(threadKey(account: $0, companionID: companionID)) }
        return Self.merged(messages, thread: thread ?? Thread())
    }

    nonisolated private static func merged(_ messages: [FigmaChatMessage], thread: Thread) -> [FigmaChatMessage] {
        let cached = messages.filter { message in
            guard message.isProactiveInboxMessage != true else { return false }
            // Older app versions saved proactive selfies as separate assistant photo bubbles.
            guard !message.fromUser,
                  case .photo(_, let caption, _) = message.kind else { return true }
            return caption != "📸 Selfie"
        }
        guard !thread.entries.isEmpty else { return cached }

        var merged = cached
        for entry in thread.entries {
            let identity = entry.identity
            let text = "💭 \(identity.content)"
            var id = Int(identity.date.timeIntervalSince1970 * 1_000)
            if let oldIndex = merged.firstIndex(where: { message in
                guard !message.fromUser, message.isProactiveInboxMessage != true,
                      case .text(let content) = message.kind, content == text else { return false }
                let legacy = ProactiveMessageIdentity(
                    id: nil, content: identity.content, date: Date(timeIntervalSince1970: Double(message.id) / 1_000)
                )
                return identity.matches(legacy)
            }) {
                id = merged.remove(at: oldIndex).id
            }
            while merged.contains(where: { $0.id == id }) { id += 1 }
            let time = FigmaChatMessage.currentTimeString(date: identity.date)
            merged.append(FigmaChatMessage(
                id: id, fromUser: false, kind: .text(text), time: time,
                isProactiveInboxMessage: true, proactiveMessageID: identity.id, vivienneStoryEvent: entry.storyEvent
            ))
        }
        return merged.sorted { $0.id < $1.id }
    }

    func deleteMessages(for companionID: String) {
        guard let account = BackendAuth.sessionUserID else { return }
        let key = threadKey(account: account, companionID: companionID)
        persist(Thread(deletedAt: .now, since: load(key).since), key: key)
    }

    func purge(account: String) {
        let defaults = UserDefaults.standard
        let prefix = "velora.proactive.inbox.\(account)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
        // A delayed deletion for another account cannot clear current pushes.
        if BackendAuth.sessionUserID == account { pendingPushes.removeAll() }
        queuedPushFetches = queuedPushFetches.filter { !$0.hasPrefix(prefix) }
        if pendingRoute?.account == account { pendingRoute = nil }
        revision += 1
    }

    private func store(_ entries: [Entry], account: String, companionID: String, since: String) {
        let key = threadKey(account: account, companionID: companionID)
        var thread = load(key)
        let olderEntries = thread.entries
        for incoming in entries where incoming.identity.date > (thread.deletedAt ?? .distantPast) {
            if let index = thread.entries.firstIndex(where: { $0.identity.matches(incoming.identity) }) {
                thread.entries[index] = incoming
            } else {
                thread.entries.append(incoming)
            }
        }
        thread.entries.sort { $0.identity.date < $1.identity.date }
        thread.entries = Array(thread.entries.suffix(80))
        thread.since = since
        persist(thread, key: key)
        guard thread.entries != olderEntries else { return }
        notify(companionID)
    }

    private func notify(_ companionID: String) {
        NotificationCenter.default.post(name: .didReceiveProactiveMessage, object: nil, userInfo: ["companion_id": companionID])
    }

    private func threadKey(account: String, companionID: String) -> String {
        Self.key(account: account, companionID: companionID)
    }

    nonisolated private static func key(account: String, companionID: String) -> String {
        "velora.proactive.inbox.\(account).\(companionID)"
    }

    private func load(_ key: String) -> Thread { Self.readThread(key) }

    nonisolated private static func readThread(_ key: String) -> Thread {
        guard let data = UserDefaults.standard.data(forKey: key),
              let thread = try? JSONDecoder().decode(Thread.self, from: data) else { return Thread() }
        return thread
    }

    private func persist(_ thread: Thread, key: String) {
        if let data = try? JSONEncoder().encode(thread) {
            UserDefaults.standard.set(data, forKey: key)
            revision += 1
        }
    }
}

@MainActor
@Observable
final class ProactivePreferencesStore {
    static let shared = ProactivePreferencesStore()

    private struct PendingChat: Codable {
        let companion: ProactiveCompanion
        let timezone: String
        var turn: ProactiveCompletedTurn
        let completedAt: Date
        var receiptOnly: Bool?
    }

    private let service = ProactiveService()
    private(set) var account: String?
    private var accountVersion = UUID()
    private var generation = UUID()
    private var refreshTask: Task<Void, Never>?
    private var pendingChats: [PendingChat] = []
    private var isSendingChats = false
    private var shouldRefreshAfterSaving = false
    private(set) var preferences: ProactivePreferences?
    private(set) var isLegacy = false
    private(set) var isSaving = false
    private(set) var hasError = false
    private(set) var authorizationStatus: UNAuthorizationStatus?
    private(set) var deviceRegistered = false
    private(set) var chattedCompanions: [CompanionProfile] = []

    private var explanationKey: String? { account.map { "velora.proactive.defaultExplained." + $0 } }
    private var declineKey: String? { account.map { "velora.proactive.pendingDecline." + $0 } }

    private func chatKey(_ account: String) -> String { "velora.proactive.chattedCompanions." + account }
    private func queueKey(_ account: String) -> String { "velora.proactive.completedTurns." + account }

    func updatePermission(_ status: UNAuthorizationStatus) {
        authorizationStatus = status
    }

    func refresh() async {
        updateAccount()
        guard account != nil, !isSaving else { return }
        if let refreshTask {
            await refreshTask.value
            return
        }
        let generation = generation
        let task = Task { await load(generation: generation) }
        refreshTask = task
        await task.value
        guard generation == self.generation else { return }
        refreshTask = nil
        if let declineKey, UserDefaults.standard.bool(forKey: declineKey), let preferences {
            if preferences.status == .disabled {
                UserDefaults.standard.removeObject(forKey: declineKey)
            } else {
                _ = await save(.disable, trackOptOut: false)
            }
        }
    }

    private func load(generation: UUID) async {
        guard let account else { return }
        do {
            let result = try await service.preferences(expectedAccount: account)
            guard generation == self.generation, account == BackendAuth.sessionUserID else { return }
            preferences = result
            isLegacy = result == nil
            reconcilePendingChats(using: result, account: account)
            deviceRegistered = PushNotificationManager.shared.registeredForCurrentAccount
            hasError = false
        } catch {
            guard generation == self.generation, account == BackendAuth.sessionUserID else { return }
            hasError = true
        }
    }

    func updateAccount() {
        let newAccount = BackendAuth.sessionUserID
        guard account != newAccount else { return }
        account = newAccount
        accountVersion = UUID()
        if let newAccount { ProactiveSettingsStore.claimLegacyPreferences(for: newAccount) }
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        pendingChats.removeAll()
        if let newAccount, let data = UserDefaults.standard.data(forKey: queueKey(newAccount)),
           let queue = try? JSONDecoder().decode([PendingChat].self, from: data) {
            pendingChats = Array(queue.suffix(20))
            discardExpiredChats(account: newAccount)
        }
        isSendingChats = false
        shouldRefreshAfterSaving = false
        preferences = nil
        isLegacy = false
        isSaving = false
        hasError = false
        deviceRegistered = false
        if let newAccount, let data = UserDefaults.standard.data(forKey: chatKey(newAccount)),
           let saved = try? JSONDecoder().decode([CompanionProfile].self, from: data) {
            chattedCompanions = saved
        } else {
            chattedCompanions = []
        }
        ProactiveInbox.shared.authenticationChanged()
    }

    func purge(account: String) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: chatKey(account))
        defaults.removeObject(forKey: queueKey(account))
        defaults.removeObject(forKey: "velora.proactive.consentOffered." + account)
        defaults.removeObject(forKey: "velora.proactive.pendingDecline." + account)
        defaults.removeObject(forKey: "velora.proactive.defaultExplained." + account)
        ProactiveSettingsStore.purge(account: account)
        ProactiveInbox.shared.purge(account: account)
        updateAccount()
    }

    func recordCompletedChat(with companion: CompanionProfile, turn: ProactiveCompletedTurn, expectedAccount: String) async {
        updateAccount()
        guard account == expectedAccount else { return }
        var updated = chattedCompanions.filter { $0.id != companion.id }
        updated.insert(companion, at: 0)
        chattedCompanions = Array(updated.prefix(64))
        if let data = try? JSONEncoder().encode(chattedCompanions) {
            UserDefaults.standard.set(data, forKey: chatKey(expectedAccount))
        }
        // A trial or purchase may have started since the last preferences
        // load. Re-check the gateway before dropping the first eligible turn.
        if preferences?.eligible == false, AppEntitlements.shared.tier == .pro {
            await refresh()
            guard account == expectedAccount, account == BackendAuth.sessionUserID else { return }
        }
        let legacyOff = ProactiveSettingsStore.wasDisabled(for: companion.id)
        let isOff = legacyOff || preferences.map { !allowsChatExcerpts($0, for: companion.id) } == true
        guard !isOff || turn.replyToMessageID != nil || legacyOff else { return }
        pendingChats.append(PendingChat(
            companion: companion.proactiveProfile, timezone: TimeZone.current.identifier,
            turn: preferences != nil && !isOff ? turn : turn.withoutExcerpts(receiptOnly: isOff ? true : nil),
            completedAt: .now, receiptOnly: isOff ? true : nil
        ))
        if pendingChats.count > 20 { pendingChats.removeFirst() }
        persistPendingChats(account: expectedAccount)
        await retryCompletedChats()
    }

    func retryCompletedChats() async {
        guard !pendingChats.isEmpty, !isSendingChats, let account, account == BackendAuth.sessionUserID else { return }
        let accountVersion = self.accountVersion
        isSendingChats = true
        defer { if accountVersion == self.accountVersion { isSendingChats = false } }
        discardExpiredChats(account: account)
        if preferences?.eligible != true, !isLegacy { await refresh() }
        guard accountVersion == self.accountVersion, account == BackendAuth.sessionUserID else { return }
        if isLegacy || preferences?.supportsMultipleCompanions == false {
            pendingChats.removeAll()
            persistPendingChats(account: account)
            return
        }
        guard preferences != nil else { return }

        while let chat = pendingChats.first, let preferences,
              accountVersion == self.accountVersion, account == BackendAuth.sessionUserID {
            if preferences.eligible, ProactiveSettingsStore.wasDisabled(for: chat.companion.id),
               !preferences.disabledCompanionIDs.contains(chat.companion.id) {
                let saved = await save(.disableRole(chat.companion.id), expectedAccount: account, trackOptOut: false)
                guard saved, self.preferences?.disabledCompanionIDs.contains(chat.companion.id) == true else { return }
                continue
            }
            let receiptOnly = chat.receiptOnly == true || !allowsChatExcerpts(preferences, for: chat.companion.id)
            if receiptOnly, chat.turn.replyToMessageID == nil {
                pendingChats.removeFirst()
                persistPendingChats(account: account)
                continue
            }
            let generation = self.generation
            let turn = receiptOnly ? chat.turn.withoutExcerpts(receiptOnly: true) : chat.turn
            let action = ProactivePreferenceAction.chat(chat.companion, timezone: chat.timezone, turn: turn.withCompletedAt(chat.completedAt))
            do {
                let result = try await service.updatePreferences(action, expectedAccount: account)
                guard accountVersion == self.accountVersion, account == BackendAuth.sessionUserID else { return }
                if !receiptOnly { VeloraAnalytics.proactiveTurnAccepted(enabled: result.isEnabled(for: chat.companion.id)) }
                pendingChats.removeAll { $0.turn.id == chat.turn.id }
                persistPendingChats(account: account)
                if !isSaving, generation == self.generation {
                    self.generation = UUID()
                    refreshTask?.cancel()
                    refreshTask = nil
                    self.preferences = result
                    reconcilePendingChats(using: result, account: account)
                } else if isSaving {
                    shouldRefreshAfterSaving = true
                } else {
                    await refresh()
                }
            } catch ProactiveError.serverError(let status) where status == 400 || status == 403 || status == 404 || status == 422 {
                guard accountVersion == self.accountVersion, account == BackendAuth.sessionUserID else { return }
                pendingChats.removeAll { $0.turn.id == chat.turn.id }
                persistPendingChats(account: account)
            } catch {
                return
            }
        }
    }

    private func allowsChatExcerpts(_ preferences: ProactivePreferences, for companionID: String) -> Bool {
        preferences.acceptsCompletedTurn(for: companionID, legacyOptOut: ProactiveSettingsStore.wasDisabled(for: companionID))
    }

    private func reconcilePendingChats(using preferences: ProactivePreferences?, account: String) {
        if let preferences, preferences.supportsMultipleCompanions {
            for index in pendingChats.indices where !allowsChatExcerpts(preferences, for: pendingChats[index].companion.id) {
                pendingChats[index].receiptOnly = true
                pendingChats[index].turn = pendingChats[index].turn.withoutExcerpts(receiptOnly: true)
            }
            pendingChats.removeAll {
                guard $0.receiptOnly == true, $0.turn.replyToMessageID == nil else { return false }
                let id = $0.companion.id
                return !preferences.eligible || preferences.disabledCompanionIDs.contains(id) || !ProactiveSettingsStore.wasDisabled(for: id)
            }
        } else {
            pendingChats.removeAll()
        }
        discardExpiredChats(account: account)
    }

    private func discardExpiredChats(account: String) {
        let cutoff = Date.now.addingTimeInterval(-72 * 3_600)
        pendingChats.removeAll { $0.completedAt < cutoff }
        persistPendingChats(account: account)
    }

    private func persistPendingChats(account: String) {
        if pendingChats.isEmpty {
            UserDefaults.standard.removeObject(forKey: queueKey(account))
        } else if let data = try? JSONEncoder().encode(pendingChats) {
            UserDefaults.standard.set(data, forKey: queueKey(account))
        }
    }

    func markDefaultsExplained(for companionID: String) -> Bool {
        guard let explanationKey, account == BackendAuth.sessionUserID,
              let preferences, preferences.supportsMultipleCompanions, preferences.eligible,
              preferences.masterIsOn, preferences.isEnabled(for: companionID),
              !UserDefaults.standard.bool(forKey: explanationKey) else { return false }
        UserDefaults.standard.set(true, forKey: explanationKey)
        return true
    }

    func save(_ action: ProactivePreferenceAction, expectedAccount: String? = nil, trackOptOut: Bool = true) async -> Bool {
        updateAccount()
        guard let account, expectedAccount == nil || account == expectedAccount,
              let previous = preferences, !isSaving else { return false }
        generation = UUID()
        let generation = generation
        refreshTask?.cancel()
        refreshTask = nil
        isSaving = true
        defer {
            if generation == self.generation {
                isSaving = false
                if shouldRefreshAfterSaving {
                    shouldRefreshAfterSaving = false
                    Task { await refresh() }
                }
                if !pendingChats.isEmpty, !isSendingChats { Task { await retryCompletedChats() } }
            }
        }
        do {
            let result = try await service.updatePreferences(action, expectedAccount: account)
            guard generation == self.generation, account == BackendAuth.sessionUserID else { return false }
            preferences = result
            if case .enable(let companion, _) = action, result.isEnabled(for: companion.id) {
                ProactiveSettingsStore.setEnabled(true, for: companion.id)
            }
            reconcilePendingChats(using: result, account: account)
            deviceRegistered = PushNotificationManager.shared.registeredForCurrentAccount
            hasError = false
            if let declineKey { UserDefaults.standard.removeObject(forKey: declineKey) }
            switch action {
            case .disable where trackOptOut && previous.masterIsOn && !result.masterIsOn:
                VeloraAnalytics.proactiveMessagesTurnedOff(scope: "all")
            case .disableRole(let id) where trackOptOut && previous.isEnabled(for: id) && !result.isEnabled(for: id):
                VeloraAnalytics.proactiveMessagesTurnedOff(scope: "role")
            default:
                break
            }
            return true
        } catch {
            guard generation == self.generation, account == BackendAuth.sessionUserID else { return false }
            hasError = true
            return false
        }
    }
}

/// App-level notifications master switch backing the Account Settings
/// toggle. OFF unregisters the device from APNs; ON re-registers.
enum PushMasterSwitch {
    private static let key = "velora.notificationsMasterOn"
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
