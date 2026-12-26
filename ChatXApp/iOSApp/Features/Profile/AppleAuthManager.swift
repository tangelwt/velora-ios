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

    /// Sign-out returns to guest-local mode: no new guest identity is
    /// minted, guest-local data stays on device, and the real
    /// account's namespace is left intact for its next sign-in.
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
        let previousAccount = BackendAuth.sessionUserID
        do {
            if let installationID = UUID(uuidString: PushNotificationManager.userId) {
                _ = try? await BackendSession.shared.bootstrap(installationID: installationID)
            }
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
            // Every signed-out namespace merges into the real account:
            // guest-local assets built up before sign-in, a legacy
            // guest-row namespace from before the conventional model,
            // and any identity bootstrap dropped as unmapped. Sources
            // are removed by the merge, so nothing can merge twice and
            // chat/created/favorites/memories/avatar follow the account
            // (owner requirement 2026-12-25).
            var sources: [String] = [AccountLocalCache.guestLocalID]
            if let mergedFrom = result.mergedFromUserId { sources.append(mergedFrom) }
            if let previousAccount { sources.append(previousAccount) }
            if let pending = BackendSession.pendingLegacyMigrationUserID { sources.append(pending) }
            for source in sources where source != result.userId {
                migrateLocalIdentity(from: source, to: result.userId)
            }
            BackendSession.clearPendingLegacyMigration()
            if result.accountSwitched == true {
                ProactivePreferencesStore.shared.updateAccount()
            }
            // Complete profile from the sign-in response itself.
            await applyRestoreData(result.restoreData, account: result.userId)
            // Assets that only existed locally while signed out now
            // belong to the real account on the server too, and the
            // transaction identity mapped by link refreshes tier/energy
            // (signed-out subscription, queued receipts).
            await syncMergedLocalAssets(account: result.userId)
            CompanionMemorySync.shared.retryPending()
            await AppEntitlements.shared.reconcile()
            print("[AppleAuth] Account linked to server")
        } catch {
            print("[AppleAuth] Server link failed: \(error)")
            // No session was issued, so do not present as signed in:
            // clearing the local Apple identity brings the sign-in
            // button back for a retry. Guest-local data is untouched.
            if BackendAuth.sessionUserID == nil {
                let defaults = UserDefaults.standard
                defaults.removeObject(forKey: userIdKey)
                defaults.removeObject(forKey: displayNameKey)
                defaults.removeObject(forKey: emailKey)
                userIdentifier = nil
                self.displayName = nil
                self.email = nil
            }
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

    /// Signed-in restore of the real account's own data. Signed out
    /// this is skipped entirely: guest-local data is already on device
    /// and the backend holds no guest assets to restore.
    /// Idempotent: restoreCompanions skips ids already present locally.
    func restoreByDeviceId() async {
        guard AccountLocalCache.accountID != nil else { return }
        // No Pro gate (2026-12-25): the signed-in real account's own
        // creation/favorites/chat/memories must always present, free
        // tier included. Withholding them read as lost data.
        // Capture the account before the fetch: everything below writes
        // into the CURRENT account's namespace, so a switch during the
        // fetch would land this account's cloud data in the next one's
        // cache. Discard the late result instead.
        guard let account = AccountLocalCache.accountID,
              let result = try? await proactiveService.fetchMyData(accountId: account),
              let data = result.data,
              AccountLocalCache.isStillCurrent(account) else { return }
        await applyRestoreData(data, account: account)
    }

    /// Applies a complete server profile (sign-in response or restore)
    /// to the current account namespace and refreshes the UI lists.
    private func applyRestoreData(_ data: RestoreData, account: String?) async {
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let restoredCompanionCount = restoreCompanions(data.companions ?? [])
        let restoredOverrideCount = restoreOfficialAvatarOverrides(data.companions ?? [])
        _ = restoreMemories(data.memories ?? [])
        restoreFavorites(data)
        restoreChatMessages(data.chat_messages ?? [])
        await restoreProfileAvatar(data, account: account)
        guard AccountLocalCache.isStillCurrent(account) else { return }
        if restoredCompanionCount > 0 || restoredOverrideCount > 0 {
            NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
        }
        NotificationCenter.default.post(name: .didRestoreFavorites, object: nil)
        // Local-only chats (never synced before) upload under the real
        // account so the next device sees the same complete account.
        await uploadLocalChatMessages(account: account)
    }

    /// Full on-device identity merge: defaults/profile file/avatar
    /// (AccountLocalCache) plus SwiftData memory rows.
    func migrateLocalIdentity(from source: String, to target: String) {
        guard source != target, !source.isEmpty, !target.isEmpty else { return }
        AccountLocalCache.migrateAccountNamespace(from: source, to: target)
        migrateMemoryNamespaces(from: source, to: target)
    }

    /// Upgrade path: bootstrap dropped a legacy guest session and
    /// recorded its namespace. Signed out, that data becomes the
    /// guest-local data (preserved, not stranded); if an Apple
    /// identity is present the merge waits for sign-in, which folds it
    /// into the real account instead. Returns true when a merge ran.
    @discardableResult
    func migratePendingLegacyGuestIfNeeded() -> Bool {
        guard !isLoggedIn, AccountLocalCache.accountID == nil,
              let pending = BackendSession.pendingLegacyMigrationUserID,
              pending != AccountLocalCache.guestLocalID else { return false }
        migrateLocalIdentity(from: pending, to: AccountLocalCache.guestLocalID)
        BackendSession.clearPendingLegacyMigration()
        NotificationCenter.default.post(name: .didEnterGuestLocal, object: nil)
        return true
    }

    /// Uploads what signed-out use created locally — created
    /// companions and favorites — under the real account, so the
    /// account is complete on the server and on the next device.
    /// Chat history uploads inside applyRestoreData; memories sync
    /// through CompanionMemorySync's staged queue.
    private func syncMergedLocalAssets(account: String) async {
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let created = (try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? []
        for profile in created {
            guard AccountLocalCache.isStillCurrent(account) else { return }
            await PushNotificationManager.shared.syncCompanion(
                id: profile.id,
                name: profile.displayName,
                personality: profile.systemPromptProfile,
                voiceId: profile.voiceId,
                avatarUrl: profile.remoteAvatarURL ?? "",
                visibility: profile.isPubliclyVisible ? "public" : "private",
                expectedAccount: account
            )
        }
        let favorites = AccountLocalCache.stringArray(forLegacyKey: "velora.savedCompanionIDs") ?? []
        for companionId in favorites {
            guard AccountLocalCache.isStillCurrent(account) else { return }
            try? await proactiveService.setCompanionLiked(
                userId: account, companionId: companionId, liked: true
            )
        }
    }

    private func migrateMemoryNamespaces(from source: String, to target: String) {
        let context = PersistenceController.shared.mainContext
        let sourcePrefix = "velora.account.\(source).companion."
        let targetPrefix = "velora.account.\(target).companion."
        guard let items = try? context.fetch(FetchDescriptor<StoredMemoryItem>()) else { return }
        var changed = false
        for item in items where item.namespace.hasPrefix(sourcePrefix) {
            item.namespace = targetPrefix + String(item.namespace.dropFirst(sourcePrefix.count))
            changed = true
        }
        if changed { try? context.save() }
    }

    /// Server chat history merges into the local thread per companion
    /// (dedupe by sender+text multiset, server order preserved).
    private func restoreChatMessages(_ serverMessages: [ServerChatMessage]) {
        guard !serverMessages.isEmpty, AccountLocalCache.accountID != nil else { return }
        let grouped = Dictionary(grouping: serverMessages, by: \.companion_id)
        for (companionId, messages) in grouped {
            let key = "velora.chatHistory.\(companionId)"
            let existingData = AccountLocalCache.data(forLegacyKey: key)
            let existing = existingData.flatMap {
                try? JSONDecoder().decode([FigmaChatMessage].self, from: $0)
            } ?? []
            var seen: [String: Int] = [:]
            for message in existing {
                seen["\(message.fromUser)|\(message.textContent)", default: 0] += 1
            }
            var merged = existing
            for serverMessage in messages where !serverMessage.content.isEmpty {
                let fromUser = serverMessage.role == "user"
                let dedupeKey = "\(fromUser)|\(serverMessage.content)"
                if let count = seen[dedupeKey], count > 0 {
                    seen[dedupeKey] = count - 1
                    continue
                }
                merged.append(FigmaChatMessage(
                    id: (merged.map(\.id).max() ?? 0) + 1,
                    fromUser: fromUser,
                    kind: .text(serverMessage.content),
                    time: ""
                ))
            }
            if merged.count != existing.count,
               let data = try? JSONEncoder().encode(Array(merged.suffix(200))) {
                AccountLocalCache.set(data, forLegacyKey: key)
            }
        }
    }

    private func uploadLocalChatMessages(account: String?) async {
        guard let account, AccountLocalCache.isStillCurrent(account) else { return }
        let prefix = "velora.account.\(account).chatHistory."
        let keys = UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(prefix) }
        for key in keys {
            guard AccountLocalCache.isStillCurrent(account) else { return }
            let companionId = String(key.dropFirst(prefix.count))
            guard let data = UserDefaults.standard.data(forKey: key),
                  let messages = try? JSONDecoder().decode([FigmaChatMessage].self, from: data),
                  !messages.isEmpty else { continue }
            let payload: [[String: String]] = messages.compactMap { message in
                let text = message.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, message.isProactiveInboxMessage != true else { return nil }
                return [
                    "id": "\(account)-\(companionId)-\(message.id)",
                    "role": message.fromUser ? "user" : "assistant",
                    "content": text
                ]
            }
            guard !payload.isEmpty else { continue }
            try? await proactiveService.syncChatMessages(
                userId: account, companionId: companionId, messages: payload
            )
        }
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
        // Complete account for every tier (2026-12-25): creation,
        // favorites, chat and memories present right after real sign-in.
        await applyRestoreData(data, account: account)
    }

    // Includes retired seeds (nyx, celeste) and the Live host (ivy) so stale
    // server data can never restore any official id as a user-created profile.
    private static let officialIds = Set(CompanionProfile.officialDiscover.map(\.id))
        .union(["nyx", "celeste", CompanionProfile.liveHost.id])

    private func restoreCompanions(_ companions: [RestoredCompanion]) -> Int {
        // pub- ids are catalog characters, including Odette and Emmeline.
        // Chat sync used to stub those rows with the id as the name, and
        // restoring them as private creations put a second copy in Chats.
        let userCreated = companions.filter {
            !Self.officialIds.contains($0.id) && !$0.id.hasPrefix("pub-")
        }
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
                displayName: rc.name ?? "Custom companion",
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
    /// Legacy guest session cleaned up into guest-local mode; root
    /// reloads lists under the guest-local namespace.
    static let didEnterGuestLocal = Notification.Name("didEnterGuestLocal")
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
