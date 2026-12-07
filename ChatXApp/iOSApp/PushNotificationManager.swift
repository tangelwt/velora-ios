import UIKit
import UserNotifications
import Security
import ChatXNetworking
import ChatXIAP

final class PushNotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = PushNotificationManager()

    private let proactiveService = ProactiveService()
    private var deviceToken: String?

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

    func requestPermissionAndRegister() {
        // App-level master switch (Account Settings toggle): when the user
        // turned notifications off in-app, never re-register at launch.
        guard PushMasterSwitch.isOn else { return }
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    func configureNotificationHandling() {
        UNUserNotificationCenter.current().delegate = self
    }

    func didRegisterToken(_ tokenData: Data) {
        let token = tokenData.map { String(format: "%02x", $0) }.joined()
        self.deviceToken = token
        print("[Push] APNs token registered")

        Task {
            await registerWithServer(token: token)
        }
    }

    /// Re-sends the stored APNs token. Called after the gateway session is
    /// bootstrapped — a token that arrived earlier hit a 401 (no session yet)
    /// and would otherwise stay unregistered until the next launch. The
    /// server upsert is idempotent, so a duplicate send is harmless.
    func retryServerRegistrationIfNeeded() async {
        guard let token = deviceToken else { return }
        await registerWithServer(token: token)
    }

    func didFailToRegister(_ error: Error) {
        print("[Push] Registration failed: \(error.localizedDescription)")
    }

    /// Fire-and-forget server sync for the Account Settings toggle.
    func setPushMuted(_ muted: Bool) {
        Task {
            do {
                try await proactiveService.setPushMuted(userId: Self.userId, muted: muted)
                print("[Push] Server mute set to \(muted)")
            } catch {
                print("[Push] Server mute failed: \(error)")
            }
        }
    }

    private func registerWithServer(token: String) async {
        let tier = await MainActor.run { AppEntitlements.shared.tier.rawValue }
        let energyBalance = await currentEnergyBalance()
        do {
            try await proactiveService.registerDevice(
                userId: Self.userId,
                apnsToken: token,
                timezone: TimeZone.current.identifier,
                tier: tier,
                energyBalance: energyBalance
            )
            print("[Push] Device registered with server (energy: \(energyBalance))")
        } catch {
            print("[Push] Server registration failed: \(error)")
        }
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
        handleIncomingPush(notification.request.content.userInfo)
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let velora = userInfo["velora"] as? [String: Any],
           let companionId = velora["companion_id"] as? String {
            VeloraAnalytics.proactivePushOpened(companionId: companionId)
            NotificationCenter.default.post(
                name: .didTapProactiveNotification,
                object: nil,
                userInfo: ["companion_id": companionId]
            )
        }
        completionHandler()
    }

    private func handleIncomingPush(_ userInfo: [AnyHashable: Any]) {
        guard let velora = userInfo["velora"] as? [String: Any],
              let companionId = velora["companion_id"] as? String,
              let message = velora["message"] as? String else { return }

        let mood = velora["mood"] as? String
        let imageUrl = velora["image_url"] as? String

        persistProactiveMessage(companionId: companionId, message: message, imageUrl: imageUrl)

        NotificationCenter.default.post(
            name: .didReceiveProactiveMessage,
            object: nil,
            userInfo: [
                "companion_id": companionId,
                "message": message,
                "mood": mood as Any,
                "image_url": imageUrl as Any
            ]
        )
    }

    private func persistProactiveMessage(companionId: String, message: String, imageUrl: String? = nil) {
        let key = "velora.chatHistory.\(companionId)"
        var messages: [FigmaChatMessage] = []
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([FigmaChatMessage].self, from: data) {
            messages = decoded
        }
        let textMsg = FigmaChatMessage(
            id: FigmaChatMessage.nextId(),
            fromUser: false,
            kind: .text("💭 \(message)"),
            time: FigmaChatMessage.currentTimeString()
        )
        messages.append(textMsg)
        if let imgUrl = imageUrl {
            let photoMsg = FigmaChatMessage(
                id: FigmaChatMessage.nextId() + 1,
                fromUser: false,
                kind: .photo(unlocked: true, caption: "📸 Selfie", imageUrl: imgUrl),
                time: FigmaChatMessage.currentTimeString()
            )
            messages.append(photoMsg)
        }
        let trimmed = Array(messages.suffix(80))
        if let encoded = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
}

extension Notification.Name {
    static let didTapProactiveNotification = Notification.Name("didTapProactiveNotification")
    static let didReceiveProactiveMessage = Notification.Name("didReceiveProactiveMessage")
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
