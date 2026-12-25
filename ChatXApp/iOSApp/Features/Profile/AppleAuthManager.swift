import Foundation
import AuthenticationServices
import SwiftUI
import SwiftData
import ChatXNetworking
import ChatXCore
import ChatXStorage

@MainActor
@Observable
final class AppleAuthManager {

    static let shared = AppleAuthManager()

    private let userIdKey = "chatx.auth.appleUserId"
    private let displayNameKey = "chatx.auth.appleDisplayName"
    private let emailKey = "chatx.auth.appleEmail"
    private let memberSinceKey = "chatx.auth.memberSince"
    private let proactiveService = ProactiveService()

    private(set) var userIdentifier: String?
    private(set) var displayName: String?
    private(set) var email: String?
    private(set) var memberSince: Date?

    var isLoggedIn: Bool { userIdentifier != nil }

    private init() {
        let defaults = UserDefaults.standard
        self.userIdentifier = defaults.string(forKey: userIdKey)
        self.displayName = defaults.string(forKey: displayNameKey)
        self.email = defaults.string(forKey: emailKey)
        self.memberSince = defaults.object(forKey: memberSinceKey) as? Date
    }

    func handleAuthorization(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let auth):
            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential else { return }
            let userId = credential.user
            let name: String? = {
                guard let n = credential.fullName else { return nil }
                let parts = [n.familyName, n.givenName].compactMap { $0 }
                let joined = parts.joined()
                return joined.isEmpty ? nil : joined
            }()
            let mail = credential.email
            guard let tokenData = credential.identityToken,
                  let identityToken = String(data: tokenData, encoding: .utf8),
                  !identityToken.isEmpty else {
                print("[AppleAuth] Missing identity token")
                return
            }

            self.userIdentifier = userId
            UserDefaults.standard.set(userId, forKey: userIdKey)

            if self.memberSince == nil {
                let now = Date()
                self.memberSince = now
                UserDefaults.standard.set(now, forKey: memberSinceKey)
            }

            if let name {
                self.displayName = name
                UserDefaults.standard.set(name, forKey: displayNameKey)
            }
            if let mail {
                self.email = mail
                UserDefaults.standard.set(mail, forKey: emailKey)
            }

            VeloraAnalytics.appleSignInCompleted()

            Task {
                // Bind the whole post-sign-in chain to this identity: if
                // the user signs out or switches Apple ID while linking,
                // the late steps must not run under the next account.
                guard self.userIdentifier == userId else { return }
                await linkToServer(identityToken: identityToken, displayName: name ?? self.displayName, email: mail ?? self.email)
                guard self.userIdentifier == userId else { return }
                await ProactivePreferencesStore.shared.refresh()
                guard self.userIdentifier == userId else { return }
                await PushNotificationManager.shared.prepareRemoteNotifications()
                guard self.userIdentifier == userId else { return }
                await performRestore()
            }

        case .failure(let error):
            print("[AppleAuth] sign in failed: \(error)")
        }
    }

    /// User-edited display name (owner request 2026-07-17: tapping the name
    /// on Me/Profile edits it). Persists locally; synced to the server when
    /// signed in.
    func updateDisplayName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        displayName = trimmed
        UserDefaults.standard.set(trimmed, forKey: displayNameKey)
        if userIdentifier != nil {
            Task {
                try? await proactiveService.setProfileName(trimmed)
            }
        }
    }

    func signOut() {
        BackendSession.shared.clearCredentials()
        ProactivePreferencesStore.shared.updateAccount()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: userIdKey)
        defaults.removeObject(forKey: displayNameKey)
        defaults.removeObject(forKey: emailKey)
        self.userIdentifier = nil
        self.displayName = nil
        self.email = nil
        NotificationCenter.default.post(name: .didSignOutAccount, object: nil)
    }

    var displayLabel: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if let email, !email.isEmpty { return email }
        if let userIdentifier { return "ID " + String(userIdentifier.prefix(8)) }
        return ""
    }

    private func linkToServer(identityToken: String, displayName: String?, email: String?) async {
        do {
            let result = try await proactiveService.linkAppleAccount(
                identityToken: identityToken,
                displayName: displayName,
                email: email
            )
            // Adopt the returned session before anything else runs: on an
            // account switch it is the only credential for the wallet
            // account, and the old guest token must not be presented
            // again (owner bug 2026-12-25: link switched server-side,
            // client discarded the response, energy vanished).
            if let token = result.sessionToken, !token.isEmpty,
               let installationId = result.installationId, !installationId.isEmpty {
                let adopted = await BackendSession.shared.adoptLinkedSession(
                    token: token, userId: result.userId, installationId: installationId
                )
                print("[AppleAuth] Link session adopted: \(adopted), switched: \(result.accountSwitched == true)")
            }
            AppEntitlements.shared.applyLinkedAccount(
                tier: result.tier,
                energyBalance: result.energyBalance,
                trialExpiresAt: result.trialExpiresAt
            )
            if result.accountSwitched == true {
                ProactivePreferencesStore.shared.updateAccount()
                NotificationCenter.default.post(name: .didRestoreFavorites, object: nil)
            }
            print("[AppleAuth] Account linked to server")
        } catch {
            print("[AppleAuth] Server link failed: \(error)")
        }
    }

    func restoreFromServer() async -> RestoreResult? {
        guard let appleUserId = userIdentifier else { return nil }
        let account = AccountLocalCache.accountID
        do {
            let result = try await proactiveService.restoreAccount()
            guard userIdentifier == appleUserId,
                  AccountLocalCache.isStillCurrent(account) else { return nil }
            print("[AppleAuth] Restore result: \(result.data?.restored == true ? "data restored" : "new account")")
            return result
        } catch {
            print("[AppleAuth] Restore failed: \(error)")
            return nil
        }
    }

    // MARK: - Restore flow

    /// 地基规则（老板拍板 2026-07-26，推翻 07-21 的"只给付费 Pro"）：
    /// 云端找回给所有 Pro，含试用期。免费用户的数据照常上传、永不删除，
    /// 只是不下发；订阅后立刻全部恢复。
    ///
    /// Cloud restore is a Pro feature, and the trial grants Pro — a trial that
    /// silently withholds it misrepresents what the subscription buys, while
    /// blocking it stops no abuse at all (the 7 days are claimed per device on
    /// the server, so reinstalling never re-grants them). Once the trial lapses
    /// without a subscription the tier falls back to free and restore locks
    /// itself; nothing is deleted, so subscribing later brings everything back
    /// (owner decision 2026-07-26, replacing the paid-only rule of 07-21).
    ///
    /// Reads the server-synced entitlement rather than querying StoreKit:
    /// `iapService.entitlements()` walks the full transaction history and is
    /// slow enough to stall the UI.
    private func hasCloudRestore() -> Bool {
        AppEntitlements.shared.tier == .pro
    }

    /// Device-id restore, run at every launch (no Apple login needed). The
    /// device id is Keychain-stable across reinstall, so this silently brings
    /// back the user's own created characters + memories after a reinstall.
    /// Any Pro, trial included (see `hasCloudRestore`). Idempotent:
    /// restoreCompanions skips ids already present locally.
    func restoreByDeviceId() async {
        guard hasCloudRestore() else { return }
        // Capture the account before the fetch: everything below writes
        // into the CURRENT account's namespace, so a switch during the
        // fetch would land this account's cloud data in the next one's
        // cache. Discard the late result instead.
        let account = AccountLocalCache.accountID
        let deviceId = PushNotificationManager.userId
        guard let result = try? await proactiveService.fetchMyData(deviceId: deviceId),
              let data = result.data,
              AccountLocalCache.isStillCurrent(account) else { return }
        let restoredCompanionCount = restoreCompanions(data.companions ?? [])
        let restoredOverrideCount = restoreOfficialAvatarOverrides(data.companions ?? [])
        _ = restoreMemories(data.memories ?? [])
        restoreFavorites(data)
        await restoreProfileAvatar(data, account: account)
        guard AccountLocalCache.isStillCurrent(account) else { return }

        if restoredCompanionCount > 0 || restoredOverrideCount > 0 {
            NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
        }
        NotificationCenter.default.post(name: .didRestoreFavorites, object: nil)
    }

    /// Favorites (❤️ list): merge the server's list into the local one so
    /// "My Favorites" survives a reinstall (owner 2026-07-19).
    private func restoreFavorites(_ data: RestoreData) {
        guard let favorites = data.favorites, !favorites.isEmpty else { return }
        let key = "velora.savedCompanionIDs"
        var current = Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
        current.formUnion(favorites)
        AccountLocalCache.set(Array(current).sorted(), forLegacyKey: key)
    }

    /// Me-page profile avatar: download the cloud copy to the local file
    /// MeScreen reads, if we don't already have one.
    private func restoreProfileAvatar(_ data: RestoreData, account: String?) async {
        guard AccountLocalCache.isStillCurrent(account),
              let avatarURL = data.profile_avatar_url, !avatarURL.isEmpty,
              let url = URL(string: avatarURL),
              let avatarID = AccountLocalCache.profileAvatarID() else { return }
        let localURL = CompanionAvatarStore().fileURL(for: "\(avatarID).jpg")
        if (try? Data(contentsOf: localURL)) == nil,
           let (imgData, response) = try? await URLSession.shared.data(from: url),
           (response as? HTTPURLResponse)?.statusCode == 200,
           UIImage(data: imgData) != nil,
           // The avatar file id is per account; after a switch this
           // download belongs to the previous account, not the new file.
           AccountLocalCache.isStillCurrent(account) {
            _ = try? CompanionAvatarStore().saveAvatarData(imgData, id: avatarID)
        }
    }

    private func performRestore() async {
        let account = AccountLocalCache.accountID
        guard let result = await restoreFromServer(),
              let data = result.data,
              data.restored == true,
              AccountLocalCache.isStillCurrent(account) else { return }

        // 能量/会员不用在这儿搬：钱包在服务器上认 App Store 账号（session
        // bootstrap 会把新手机指回同一个账户），换机自动跟随（老板决定 #3）。
        guard hasCloudRestore() else {
            print("[AppleAuth] Cloud restore skipped: free tier keeps data on-device only")
            return
        }

        let restoredCompanionCount = restoreCompanions(data.companions ?? [])
        let restoredOverrideCount = restoreOfficialAvatarOverrides(data.companions ?? [])
        let restoredMemoryCount = restoreMemories(data.memories ?? [])
        restoreFavorites(data)
        await restoreProfileAvatar(data, account: account)
        guard AccountLocalCache.isStillCurrent(account) else { return }
        print("[AppleAuth] Restored \(restoredCompanionCount) companions, \(restoredOverrideCount) official overrides, \(restoredMemoryCount) memories")

        if restoredCompanionCount > 0 || restoredOverrideCount > 0 {
            NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
        }
        NotificationCenter.default.post(name: .didRestoreFavorites, object: nil)

    }

    // Includes retired seeds (nyx, celeste) and the Live host (ivy) so stale
    // server data can never restore any official id as a user-created profile.
    private static let officialIds = Set(CompanionProfile.officialDiscover.map(\.id))
        .union(["nyx", "celeste", CompanionProfile.liveHost.id])

    private func restoreCompanions(_ companions: [RestoredCompanion]) -> Int {
        let userCreated = companions.filter { !Self.officialIds.contains($0.id) }
        guard !userCreated.isEmpty else { return 0 }

        let store = AccountLocalCache.profileStore()
        var existing = (try? store.loadUserCreatedProfiles()) ?? []
        let existingIds = Set(existing.map(\.id))
        var added = 0

        for rc in userCreated where !existingIds.contains(rc.id) {
            let avatarSource: CompanionAvatarSource
            if let url = rc.avatar_url, !url.isEmpty {
                avatarSource = .generatedImage(urlString: url, prompt: "")
            } else {
                avatarSource = .bundledAsset(name: "avatar_placeholder")
            }

            let visibility: CompanionPublishState = (rc.visibility?.lowercased() == "public")
                ? .published(creatorDisplayName: "You", publicSlug: rc.id.lowercased(), publishedAt: Date())
                : .privateOnly

            // The backup only stores the system prompt — but that prompt is
            // structured ("Relationship style: X. Personality: A, B. ... Age
            // range: 28-35."), so the display fields are parsed back out of it
            // (owner bug 2026-07-19: restore used to dump the whole prompt into
            // the subtitle, show no tags, and hardcode age 25 — which also made
            // every restored character share the same default bio).
            let prompt = rc.personality ?? ""
            let relationshipStyle = Self.promptField("Relationship style", in: prompt)
            let personalityRaw = Self.promptField("Personality", in: prompt)
            let tags = personalityRaw
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let ageRange = Self.promptField("Age range", in: prompt)
            let parsedAge = Int(ageRange.prefix { $0.isNumber }) ?? 25

            let profile = CompanionProfile(
                id: rc.id,
                displayName: rc.name,
                age: parsedAge,
                subtitle: relationshipStyle.isEmpty ? "Custom companion" : relationshipStyle,
                relationshipStyle: relationshipStyle.isEmpty ? "Custom" : relationshipStyle,
                personalityTags: tags,
                hobbies: [],
                systemPromptProfile: prompt,
                imageName: "avatar_placeholder",
                avatarSource: avatarSource,
                roomScene: "dim_city_loft",
                voiceId: rc.voice_id ?? "Leda",
                isOfficial: false,
                isUserCreated: true,
                isPremium: false,
                publishState: visibility,
                // Preserve the cloud avatar link so the launch avatar sync can
                // download it to a local file (display never depends on a live
                // fetch). Without this, restored avatars were left as remote-
                // only and often failed to render (owner bug 2026-07-19).
                remoteAvatarURL: (rc.avatar_url?.isEmpty == false) ? rc.avatar_url : nil
            )
            existing.append(profile)
            added += 1
        }

        if added > 0 {
            try? store.saveUserCreatedProfiles(existing)
        }
        return added
    }

    /// Restores the owner's per-account edits to OFFICIAL characters (an
    /// edited avatar synced with a cloud URL). Official ids are excluded from
    /// restoreCompanions (they can't become user-created), so their edits are
    /// re-applied here as device-local overrides — the reason an edited
    /// official avatar used to revert on reinstall (owner bug 2026-07-19).
    private func restoreOfficialAvatarOverrides(_ companions: [RestoredCompanion]) -> Int {
        var applied = 0
        let existingOverrides = OfficialOverrideStore.overrides()
        for rc in companions where Self.officialIds.contains(rc.id) {
            guard let url = rc.avatar_url, url.hasPrefix("http"),
                  let seed = CompanionProfile.officialDiscover.first(where: { $0.id == rc.id }) else { continue }
            // Skip if this avatar is already applied — avoids re-saving (and
            // resetting other fields) on every launch.
            if existingOverrides[rc.id]?.remoteAvatarURL == url { continue }
            // Keep the character PUBLIC. seed.publishState is the compiled
            // default (.privateOnly), and using it here reset an edited
            // official back to private after reinstall (owner bug 2026-07-19:
            // "editing an avatar made the character private"). Official seeds
            // are presented as public (see OfficialOverrideStore.officialRoster),
            // so match that — and preserve any explicit override the owner set.
            let publishState: CompanionPublishState = existingOverrides[rc.id]?.publishState ?? {
                if case .privateOnly = seed.publishState {
                    return .published(creatorDisplayName: "Velora", publicSlug: seed.id,
                                      publishedAt: Date(timeIntervalSince1970: 1_700_000_000))
                }
                return seed.publishState
            }()
            let override = CompanionProfile(
                id: seed.id,
                displayName: seed.displayName,
                age: seed.age,
                subtitle: seed.subtitle,
                relationshipStyle: seed.relationshipStyle,
                personalityTags: seed.personalityTags,
                hobbies: seed.hobbies,
                systemPromptProfile: seed.systemPromptProfile,
                imageName: seed.imageName,
                avatarSource: .generatedImage(urlString: url, prompt: ""),
                roomScene: seed.roomScene,
                voiceId: seed.voiceId,
                isOfficial: true,
                isUserCreated: false,
                isPremium: seed.isPremium,
                publishState: publishState,
                remoteAvatarURL: url
            )
            OfficialOverrideStore.saveOverride(override)
            applied += 1
        }
        return applied
    }

    /// Reads a "Label: value" field out of a private-companion system prompt.
    /// The value runs up to the next ". " (or the end). Returns "" if absent.
    static func promptField(_ label: String, in prompt: String) -> String {
        guard let range = prompt.range(of: "\(label): ") else { return "" }
        let rest = prompt[range.upperBound...]
        if let end = rest.range(of: ". ") {
            return String(rest[..<end.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return String(rest).trimmingCharacters(in: .whitespaces)
    }

    private func restoreMemories(_ memories: [ServerMemory]) -> Int {
        guard !memories.isEmpty, AccountLocalCache.accountID != nil else { return 0 }
        let context = PersistenceController.shared.mainContext
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var inserted = 0
        for sm in memories {
            guard let uuid = UUID(uuidString: sm.id) else { continue }
            guard let namespace = AccountLocalCache.memoryNamespace(companionID: sm.companion_id) else { continue }
            guard !CompanionMemorySync.shared.wasDeleted(uuid, namespace: namespace) else { continue }

            let descriptor = FetchDescriptor<StoredMemoryItem>(
                predicate: #Predicate { $0.id == uuid }
            )
            if (try? context.fetchCount(descriptor)) ?? 0 > 0 { continue }

            let created = iso.date(from: sm.created_at ?? "") ?? Date()
            let updated = iso.date(from: sm.updated_at ?? "") ?? created

            let item = StoredMemoryItem(
                id: uuid,
                text: sm.text,
                namespace: namespace,
                createdAt: created,
                updatedAt: updated,
                source: sm.source ?? "auto"
            )
            item.syncCompanionID = sm.companion_id
            context.insert(item)
            inserted += 1
        }

        if inserted > 0 {
            try? context.save()
        }
        return inserted
    }
}

extension Notification.Name {
    static let didRestoreCompanions = Notification.Name("didRestoreCompanions")
    static let didRestoreFavorites = Notification.Name("didRestoreFavorites")
    static let didSignOutAccount = Notification.Name("didSignOutAccount")
}

enum AdminAccess {
    private static let ownerAppleIds: Set<String> = [
        "002005.1f70ab8a48c4408abf5e0b4a02337d85.1317"
    ]

    // Same check in DEBUG and RELEASE — a blanket DEBUG bypass hid the real
    // login-gated behavior from on-device testing (owner bug 2026-07-24: a
    // takedown fired without ever signing in as the owner Apple ID).
    @MainActor
    static var isAdmin: Bool {
        guard let identifier = AppleAuthManager.shared.userIdentifier else { return false }
        return ownerAppleIds.contains(identifier)
    }
}
