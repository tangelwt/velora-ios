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
    }

    private static let userIdKey = "velora.device.userId"
    private static let keychainService = "black.velora.app.device"
    private static let keychainAccount = "device_user_id"

    /// Stable per-device id, stored in the KEYCHAIN so it survives an
    /// uninstall/reinstall on the same device (owner requirement 2026-07-19:
    /// the app identifies users by device, not login — this is what makes
    /// "reinstall can't re-claim the 7-day Pro / free energy" AND "reinstall
    /// keeps your created characters" work without signing in). UserDefaults
    /// (wiped on uninstall) and IDFV (also resets for a single-vendor app)
    /// both change on reinstall, which is why everything used to be lost.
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
        let registration = DeviceRegistration(account: account, token: token, timezone: TimeZone.current.identifier)
        guard registration != serverRegistration, registrationInFlight == nil else { return }
        registrationInFlight = registration
        defer {
            registrationInFlight = nil
            if account != BackendAuth.sessionUserID || token != deviceToken {
                Task { await retryServerRegistrationIfNeeded() }
            }
        }
        let tier = AppEntitlements.shared.tier.rawValue
        let energyBalance = await currentEnergyBalance()
        guard account == BackendAuth.sessionUserID, PushMasterSwitch.isOn else { return }
        do {
            try await proactiveService.registerDevice(
                userId: Self.userId,
                apnsToken: token,
                timezone: registration.timezone,
                tier: tier,
                energyBalance: energyBalance,
                expectedAccount: account
            )
            guard account == BackendAuth.sessionUserID, token == deviceToken, PushMasterSwitch.isOn else { return }
            serverRegistration = registration
            await ProactivePreferencesStore.shared.refresh()
        } catch {
            print("[Push] Server registration failed: \(error)")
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
            try await proactiveService.setPushMuted(userId: Self.userId, muted: muted, expectedAccount: account)
            guard account == BackendAuth.sessionUserID else { return }
            await ProactivePreferencesStore.shared.refresh()
        } catch {
            print("[Push] Server mute failed: \(error)")
        }
    }

    @MainActor
    var registeredForCurrentAccount: Bool {
        guard let serverRegistration, let token = deviceToken else { return false }
        return serverRegistration.account == BackendAuth.sessionUserID && serverRegistration.token == token
    }

    private func currentEnergyBalance() async -> Int {
        let iap = DependencyContainer.live.iapService
        return await iap.packBalance(for: "coin")
    }

    func syncCompanion(id: String, name: String, personality: String, voiceId: String, avatarUrl: String = "", visibility: String) async {
        do {
            try await proactiveService.syncCompanions(userId: Self.userId, companions: [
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
        do {
            try await proactiveService.configureProactive(
                companionId: companionId,
                userId: Self.userId,
                enabled: enabled,
                style: style
            )
        } catch {
            print("[Push] Proactive config failed: \(error)")
        }
    }

    func syncMemories(companionId: String, memories: [[String: String]]) async {
        do {
            try await proactiveService.syncMemories(
                userId: Self.userId,
                companionId: companionId,
                memories: memories
            )
        } catch {
            print("[Push] Memory sync failed: \(error)")
        }
    }

    func deleteMemory(companionId: String, memoryId: String) async {
        do {
            try await proactiveService.deleteMemory(
                userId: Self.userId,
                companionId: companionId,
                memoryId: memoryId
            )
        } catch {
            print("[Push] Memory delete failed: \(error)")
        }
    }

    func fetchMemories(companionId: String) async -> [ServerMemory] {
        do {
            return try await proactiveService.fetchMemories(
                userId: Self.userId,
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
            let date = notification.date
            Task { @MainActor in ProactiveInbox.shared.receive(payload, date: date) }
        }
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let payload = ProactivePushPayload(response.notification.request.content.userInfo) {
            let date = response.notification.date
            Task { @MainActor in ProactiveInbox.shared.receive(payload, date: date, opened: true) }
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

    private struct Entry: Codable, Equatable {
        let identity: ProactiveMessageIdentity
        let imageURL: String?
    }

    private struct Thread: Codable {
        var entries: [Entry] = []
        var deletedAt: Date?
        var since: String?
    }

    private struct PendingPush {
        let payload: ProactivePushPayload
        let date: Date
        let opened: Bool
    }

    private let service = ProactiveService()
    private var pendingPushes: [PendingPush] = []
    private var requests: Set<String> = []
    private var queuedPushes: [String: PendingPush] = [:]
    private(set) var pendingRoute: Route?
    private var revision = 0

    func authenticationChanged() {
        if pendingRoute?.account != BackendAuth.sessionUserID { pendingRoute = nil }
        guard BackendAuth.sessionUserID != nil else { return }
        let pending = pendingPushes
        pendingPushes = []
        for push in pending {
            receive(push.payload, date: push.date, opened: push.opened)
        }
    }

    func receive(_ payload: ProactivePushPayload, date: Date, opened: Bool = false) {
        guard let account = BackendAuth.sessionUserID else {
            pendingPushes = Array((pendingPushes + [PendingPush(payload: payload, date: date, opened: opened)]).suffix(20))
            return
        }
        if let recipient = payload.recipientID, recipient.lowercased() != account.lowercased() { return }

        Task { await fetch(for: payload.companionID, expectedAccount: account, push: PendingPush(payload: payload, date: date, opened: opened)) }
        if opened {
            VeloraAnalytics.proactivePushOpened(companionId: payload.companionID)
            pendingRoute = Route(account: account, companionID: payload.companionID)
        }
    }

    func consumeRoute() { pendingRoute = nil }

    func fetch(for companionID: String) async {
        await fetch(for: companionID, expectedAccount: BackendAuth.sessionUserID, push: nil)
    }

    private func fetch(for companionID: String, expectedAccount: String?, push: PendingPush?) async {
        guard let account = expectedAccount, account == BackendAuth.sessionUserID else { return }
        let key = threadKey(account: account, companionID: companionID)
        guard requests.insert(key).inserted else {
            if let push { queuedPushes[key] = push }
            return
        }
        defer {
            requests.remove(key)
            if let queued = queuedPushes.removeValue(forKey: key) {
                Task { await fetch(for: companionID, expectedAccount: account, push: queued) }
            }
        }
        if let push { attachLegacyImage(from: push, account: account, companionID: companionID) }
        do {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let plainFormatter = ISO8601DateFormatter()
            var since = load(key).since
            while account == BackendAuth.sessionUserID {
                let messages = try await service.fetchProactiveMessages(
                    userId: PushNotificationManager.userId, companionId: companionID, since: since, expectedAccount: account
                )
                guard account == BackendAuth.sessionUserID, let newest = messages.last?.sent_at, newest != since else { return }
                let entries: [Entry] = messages.compactMap { message in
                    guard let date = formatter.date(from: message.sent_at) ?? plainFormatter.date(from: message.sent_at) else { return nil }
                    let identity = ProactiveMessageIdentity(id: message.canonicalID, content: message.content, date: date)
                    return Entry(identity: identity, imageURL: message.image_url)
                }
                store(entries, account: account, companionID: companionID, since: newest)
                if let push { attachLegacyImage(from: push, account: account, companionID: companionID) }
                if messages.count < 50 { break }
                since = newest
            }
        } catch {
            // Push and previously fetched messages remain available on the device.
        }
    }

    func merge(_ messages: [FigmaChatMessage], for companionID: String) -> [FigmaChatMessage] {
        _ = revision
        let cached = messages.filter { $0.isProactiveInboxMessage != true }
        guard let account = BackendAuth.sessionUserID else { return cached }
        let thread = load(threadKey(account: account, companionID: companionID))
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
                if entry.imageURL != nil, merged.indices.contains(oldIndex),
                   case .photo(_, let caption, _) = merged[oldIndex].kind, caption == "📸 Selfie" {
                    merged.remove(at: oldIndex)
                }
            }
            while merged.contains(where: { $0.id == id }) { id += 1 }
            let time = FigmaChatMessage.currentTimeString(date: identity.date)
            merged.append(FigmaChatMessage(id: id, fromUser: false, kind: .text(text), time: time, isProactiveInboxMessage: true))
            if let url = entry.imageURL {
                var photoID = id + 1
                while merged.contains(where: { $0.id == photoID }) { photoID += 1 }
                merged.append(FigmaChatMessage(
                    id: photoID, fromUser: false, kind: .photo(unlocked: true, caption: "📸 Selfie", imageUrl: url),
                    time: time, isProactiveInboxMessage: true
                ))
            }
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
        pendingPushes.removeAll()
        queuedPushes = queuedPushes.filter { !$0.key.hasPrefix(prefix) }
        if pendingRoute?.account == account { pendingRoute = nil }
        revision += 1
    }

    private func store(_ entries: [Entry], account: String, companionID: String, since: String) {
        let key = threadKey(account: account, companionID: companionID)
        var thread = load(key)
        let olderEntries = thread.entries
        for incoming in entries where incoming.identity.date > (thread.deletedAt ?? .distantPast) {
            if let index = thread.entries.firstIndex(where: { $0.identity.matches(incoming.identity) }) {
                let saved = thread.entries[index]
                thread.entries[index] = Entry(identity: incoming.identity, imageURL: incoming.imageURL ?? saved.imageURL)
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

    private func attachLegacyImage(from push: PendingPush, account: String, companionID: String) {
        guard let content = push.payload.content, let image = push.payload.imageURL else { return }
        let key = threadKey(account: account, companionID: companionID)
        var thread = load(key)
        let identity = ProactiveMessageIdentity(id: push.payload.messageID, content: content, date: push.date)
        guard let index = thread.entries.lastIndex(where: { $0.identity.matches(identity) }),
              thread.entries[index].imageURL == nil else { return }
        thread.entries[index] = Entry(identity: thread.entries[index].identity, imageURL: image)
        persist(thread, key: key)
        notify(companionID)
    }

    private func notify(_ companionID: String) {
        NotificationCenter.default.post(name: .didReceiveProactiveMessage, object: nil, userInfo: ["companion_id": companionID])
    }

    private func threadKey(account: String, companionID: String) -> String {
        "velora.proactive.inbox.\(account).\(companionID)"
    }

    private func load(_ key: String) -> Thread {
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

    private let service = ProactiveService()
    private(set) var account: String?
    private var generation = UUID()
    private var refreshTask: Task<Void, Never>?
    private(set) var preferences: ProactivePreferences?
    private(set) var isLegacy = false
    private(set) var isSaving = false
    private(set) var hasError = false
    private(set) var authorizationStatus: UNAuthorizationStatus?
    private(set) var deviceRegistered = false
    private(set) var chattedCompanions: [CompanionProfile] = []

    private var consentKey: String? { account.map { "velora.proactive.consentOffered." + $0 } }
    private var declineKey: String? { account.map { "velora.proactive.pendingDecline." + $0 } }

    private func chatKey(_ account: String) -> String { "velora.proactive.chattedCompanions." + account }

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
                _ = await save(.disable)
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
        if let newAccount { ProactiveSettingsStore.claimLegacyPreferences(for: newAccount) }
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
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
        defaults.removeObject(forKey: "velora.proactive.consentOffered." + account)
        defaults.removeObject(forKey: "velora.proactive.pendingDecline." + account)
        ProactiveSettingsStore.purge(account: account)
        ProactiveInbox.shared.purge(account: account)
        updateAccount()
    }

    func recordChat(with companion: CompanionProfile) {
        updateAccount()
        guard let account else { return }
        var updated = chattedCompanions.filter { $0.id != companion.id }
        updated.insert(companion, at: 0)
        chattedCompanions = Array(updated.prefix(64))
        if let data = try? JSONEncoder().encode(chattedCompanions) {
            UserDefaults.standard.set(data, forKey: chatKey(account))
        }
    }

    func canOfferConsent() -> Bool {
        guard let consentKey, account == BackendAuth.sessionUserID, !hasError else { return false }
        return preferences?.canOfferConsent == true && !UserDefaults.standard.bool(forKey: consentKey)
    }

    func markConsentOffered() {
        if let consentKey { UserDefaults.standard.set(true, forKey: consentKey) }
    }

    func declineConsent() async {
        guard account == BackendAuth.sessionUserID, let declineKey else { return }
        UserDefaults.standard.set(true, forKey: declineKey)
        _ = await save(.disable)
    }

    func save(_ action: ProactivePreferenceAction, expectedAccount: String? = nil) async -> Bool {
        updateAccount()
        guard let account, expectedAccount == nil || account == expectedAccount,
              preferences != nil, !isSaving else { return false }
        generation = UUID()
        let generation = generation
        refreshTask?.cancel()
        refreshTask = nil
        isSaving = true
        defer {
            if generation == self.generation { isSaving = false }
        }
        do {
            let result = try await service.updatePreferences(action, expectedAccount: account)
            guard generation == self.generation, account == BackendAuth.sessionUserID else { return false }
            preferences = result
            deviceRegistered = PushNotificationManager.shared.registeredForCurrentAccount
            hasError = false
            if let declineKey { UserDefaults.standard.removeObject(forKey: declineKey) }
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
