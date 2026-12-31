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
    private var loginAttempt = UUID()
    private var repairedAccounts = Set<String>()

    private(set) var userIdentifier: String?
    private(set) var displayName: String?
    private(set) var email: String?
    private(set) var memberSince: Date?
    /// Sign-in progress/failure for the login button: a tap must never
    /// look like nothing happened (2026-12-30 silent-login report).
    private(set) var isSigningIn = false
    private(set) var signInErrorMessage: String?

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
                signInErrorMessage = String(localized: "Apple sign-in failed. Please try again.")
                return
            }
            isSigningIn = true
            signInErrorMessage = nil

            let attempt = UUID()
            loginAttempt = attempt
            let generation = BackendSession.shared.credentialGeneration
            Task {
                guard loginAttempt == attempt else { return }
                await linkToServer(identityToken: identityToken, displayName: name, email: mail,
                                   appleID: userId, attempt: attempt, generation: generation)
            }

        case .failure(let error):
            print("[AppleAuth] sign in failed: \(error)")
            isSigningIn = false
            if (error as? ASAuthorizationError)?.code != .canceled {
                signInErrorMessage = String(localized: "Apple sign-in failed. Please try again.")
            }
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
        finishSignOut()
    }

    /// Only the confirmed session may reset device identity or sign out the UI.
    func finishAccountDeletion(_ target: AccountDeletionTarget) -> Bool {
        guard target.clearIfCurrent() else { return false }
        PushNotificationManager.resetDeviceId()
        finishSignOut()
        return true
    }

    private func finishSignOut() {
        loginAttempt = UUID()
        isSigningIn = false
        signInErrorMessage = nil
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

    private func linkToServer(identityToken: String, displayName: String?, email: String?,
                              appleID: String, attempt: UUID, generation: UUID) async {
        do {
            let sameAppleID = userIdentifier == appleID
            let name = displayName ?? (sameAppleID ? self.displayName : nil)
            let mail = email ?? (sameAppleID ? self.email : nil)
            let result = try await proactiveService.linkAppleAccount(
                identityToken: identityToken, displayName: name, email: mail,
                deviceID: PushNotificationManager.userId.lowercased()
            )
            // No suspension between checking the initiating attempt and
            // installing the session. A late response cannot undo sign-out.
            guard loginAttempt == attempt else { return }
            guard !result.userId.isEmpty,
                  let token = result.sessionToken, !token.isEmpty,
                  let installation = result.installationId, !installation.isEmpty else {
                isSigningIn = false
                signInErrorMessage = String(localized: "Sign-in didn't finish. Please try again.")
                return
            }
            var adopted = BackendSession.shared.adoptLinkedSession(
                token: token, userId: result.userId,
                installationId: installation, expectedGeneration: generation)
            if !adopted {
                // A bootstrap racing this sign-in (foreground refresh
                // after the Apple sheet) can rotate the credential
                // generation and make the first adopt fail even though
                // link succeeded server-side. The attempt is still
                // current and no other account is signed in, so retry
                // once against the fresh generation instead of
                // silently staying signed out.
                let currentUser = BackendAuth.sessionUserID
                if currentUser == nil || currentUser == result.userId {
                    adopted = BackendSession.shared.adoptLinkedSession(
                        token: token, userId: result.userId,
                        installationId: installation,
                        expectedGeneration: BackendSession.shared.credentialGeneration)
                }
            }
            guard adopted else {
                isSigningIn = false
                signInErrorMessage = String(localized: "Sign-in didn't finish. Please try again.")
                return
            }
            isSigningIn = false
            signInErrorMessage = nil
            let defaults = UserDefaults.standard
            userIdentifier = appleID
            self.displayName = name
            self.email = mail
            defaults.set(appleID, forKey: userIdKey)
            defaults.set(name, forKey: displayNameKey)
            defaults.set(mail, forKey: emailKey)
            if memberSince == nil {
                memberSince = Date()
                defaults.set(memberSince, forKey: memberSinceKey)
            }
            VeloraAnalytics.appleSignInCompleted()
            func current() -> Bool {
                loginAttempt == attempt && userIdentifier == appleID && BackendAuth.sessionUserID == result.userId
            }
            AppEntitlements.shared.applyLinkedAccount(
                tier: result.tier,
                energyBalance: result.energyBalance,
                trialExpiresAt: result.trialExpiresAt
            )
            var sources: [String] = [AccountLocalCache.guestLocalID]
            if let mergedFrom = result.mergedFromUserId { sources.append(mergedFrom) }
            // Never import an arbitrary earlier Apple account as a guest.
            // The server explicitly names a merged guest, if any.
            for source in sources where source != result.userId {
                migrateLocalIdentity(from: source, to: result.userId)
            }
            BackendSession.clearPendingLegacyMigration()
            ProactivePreferencesStore.shared.updateAccount()
            // Complete profile from the sign-in response itself.
            await applyRestoreData(result.restoreData, account: result.userId)
            guard current() else { return }
            await syncMergedLocalAssets(account: result.userId)
            guard current() else { return }
            CompanionMemorySync.shared.retryPending()
            await AppEntitlements.shared.reconcile()
            guard current() else { return }
            await ProactivePreferencesStore.shared.refresh()
            guard current() else { return }
            await PushNotificationManager.shared.prepareRemoteNotifications()
            guard current() else { return }
            await performRestore()
        } catch {
            guard loginAttempt == attempt else { return }
            print("[AppleAuth] Server link failed: \(error)")
            isSigningIn = false
            signInErrorMessage = String(localized: "Sign-in didn't finish. Please try again.")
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
        stageLocalChatMessages(account: account)
    }

    /// Full on-device identity merge: defaults/profile file/avatar
    /// (AccountLocalCache) plus SwiftData memory rows.
    func migrateLocalIdentity(from source: String, to target: String) {
        guard source != target, !source.isEmpty, !target.isEmpty else { return }
        guard migrateMemoryNamespaces(from: source, to: target) else { return }
        AccountLocalCache.migrateAccountNamespace(from: source, to: target)
        if target != AccountLocalCache.guestLocalID {
            let pilot = SharedStoryPilot.shared
            pilot.rekeySaves(target: target, ids: pilot.guestMemoryMap(target: target))
        }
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

    /// Also upgrade installs that signed in before account-specific story IDs.
    func repairGuestStoryIDsIfNeeded(account: String) {
        guard !repairedAccounts.contains(account), account != AccountLocalCache.guestLocalID,
              migrateMemoryNamespaces(from: account, to: account) else { return }
        let pilot = SharedStoryPilot.shared
        pilot.rekeySaves(target: account, ids: pilot.guestMemoryMap(target: account))
        repairedAccounts.insert(account)
    }

    private func migrateMemoryNamespaces(from source: String, to target: String) -> Bool {
        let context = PersistenceController.shared.mainContext
        let sourcePrefix = "velora.account.\(source).companion."
        let targetPrefix = "velora.account.\(target).companion."
        let ids: [UUID: UUID] = target == AccountLocalCache.guestLocalID ? [:] : SharedStoryPilot.shared.guestMemoryMap(target: target)
        do {
            let rows = try context.fetch(FetchDescriptor<StoredMemoryItem>())
            let existing = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var changed = false
            for item in rows {
                let moving = source != target && item.namespace.hasPrefix(sourcePrefix)
                // Repair previously migrated rows still queued with guest IDs.
                guard moving || (item.namespace.hasPrefix(targetPrefix) && ids[item.id] != nil) else { continue }
                if moving { item.namespace = targetPrefix + String(item.namespace.dropFirst(sourcePrefix.count)) }
                changed = true
                guard let newID = ids[item.id] else { continue }
                if let saved = existing[newID] {
                    // Keep the most recent edit and never resurrect a deletion.
                    guard saved.namespace == item.namespace else { throw ProactiveError.serverError(409) }
                    if !saved.pendingDeletion &&
                        (item.pendingDeletion || item.updatedAt > saved.updatedAt) {
                        saved.text = item.text
                        saved.updatedAt = item.updatedAt
                        saved.source = item.source
                        if let id = item.syncCompanionID {
                            saved.stageSync(for: id, deleting: item.pendingDeletion)
                        }
                    }
                    context.delete(item)
                } else {
                    item.id = newID
                    if let id = item.syncCompanionID { item.stageSync(for: id, deleting: item.pendingDeletion) }
                }
            }
            if changed { try context.save() }
            return true
        } catch {
            context.rollback()
            return false
        }
    }

    /// Retain server IDs across restore and never enqueue restored rows as new
    /// messages. Only older local rows have no stable sync ID.
    private func restoreChatMessages(_ serverMessages: [ServerChatMessage]) {
        guard !serverMessages.isEmpty, let account = AccountLocalCache.accountID else { return }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for (companion, messages) in Dictionary(grouping: serverMessages, by: \.companion_id) {
            let key = "velora.chatHistory.\(companion)"
            let data = AccountLocalCache.data(forLegacyKey: key)
            var merged = data.flatMap { try? JSONDecoder().decode([FigmaChatMessage].self, from: $0) } ?? []
            var known = Set(merged.map { $0.uploadID(account: account, companion: companion) })
            var changed = false
            for message in messages where !message.content.isEmpty && message.role != "proactive" {
                guard known.insert(message.id).inserted else { continue }
                let fromUser = message.role == "user"
                if let index = merged.firstIndex(where: {
                    $0.syncID == nil && $0.fromUser == fromUser && $0.textContent == message.content
                }) {
                    merged[index].syncID = message.id
                    merged[index].restoredFromServer = true
                } else {
                    let date = message.created_at.flatMap { formatter.date(from: $0) }
                    merged.append(FigmaChatMessage(
                        id: (merged.map(\.id).max() ?? 0) + 1, fromUser: fromUser, kind: .text(message.content),
                        time: date.map { FigmaChatMessage.currentTimeString(date: $0) } ?? "",
                        syncID: message.id, restoredFromServer: true
                    ))
                }
                changed = true
            }
            if changed, let bytes = try? JSONEncoder().encode(Array(merged.suffix(200))) {
                AccountLocalCache.set(bytes, forLegacyKey: key)
            }
        }
    }

    private func stageLocalChatMessages(account: String?) {
        guard let account, AccountLocalCache.isStillCurrent(account) else { return }
        let prefix = "velora.account.\(account).chatHistory."
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let messages = try? JSONDecoder().decode([FigmaChatMessage].self, from: data) else { continue }
            ChatUploadQueue.shared.stage(messages, companion: String(key.dropFirst(prefix.count)), account: account)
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
        .union(["nyx", "celeste", CompanionProfile.retiredHostID])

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

        let guestIDs = SharedStoryPilot.shared.guestMemoryMap(target: AccountLocalCache.localNamespaceID)
        var inserted = 0
        for sm in memories {
            guard let uuid = UUID(uuidString: sm.id), guestIDs[uuid] == nil else { continue }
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

/// Acknowledged IDs are bounded by visible history. Unsent text remains
/// durable even when a long offline conversation rolls past the UI limit.
@MainActor
final class ChatUploadQueue {
    static let shared = ChatUploadQueue()
    private let service = ProactiveService()
    private let defaults = UserDefaults.standard
    private var workers: [String: Task<Void, Never>] = [:]

    private struct Queue: Codable {
        var acknowledged = Set<String>()
        var pending: [[String: String]] = []
    }

    private func prefix(_ account: String) -> String { "velora.account.\(account).chatOutbox." }
    private func read(_ key: String) -> Queue {
        guard let data = defaults.data(forKey: key) else { return Queue() }
        return (try? JSONDecoder().decode(Queue.self, from: data)) ?? Queue()
    }
    private func write(_ queue: Queue, key: String) {
        guard let data = try? JSONEncoder().encode(queue) else { return }
        defaults.set(data, forKey: key)
    }

    func stage(_ messages: [FigmaChatMessage], companion: String, account: String) {
        guard AccountLocalCache.accountID == account else { return }
        let key = prefix(account) + companion
        var queue = read(key)
        var pending = Set(queue.pending.compactMap { $0["id"] })
        let visible = Set(messages.map { $0.uploadID(account: account, companion: companion) })
        queue.acknowledged.formIntersection(visible)
        for message in messages {
            guard message.restoredFromServer != true, message.isProactiveInboxMessage != true,
                  message.syncIncomplete != true, message.spaceClosingID == nil,
                  message.didCompleteUserTurn != false, message.isVivienneStoryEcho != true,
                  message.vivienneStoryEvent == nil, message.id != 1 || message.fromUser else { continue }
            let text = message.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = message.uploadID(account: account, companion: companion)
            guard !text.isEmpty, !queue.acknowledged.contains(id), pending.insert(id).inserted else { continue }
            var row = ["id": id, "role": message.fromUser ? "user" : "assistant", "content": text]
            if message.id > 1_000_000_000_000 {
                let date = Date(timeIntervalSince1970: Double(message.id) / 1000)
                row["created_at"] = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            }
            queue.pending.append(row)
        }
        write(queue, key: key)
        if !queue.pending.isEmpty { start(account: account, companion: companion) }
    }

    func retryPending() {
        guard let account = AccountLocalCache.accountID else { return }
        let root = prefix(account)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(root) && !read(key).pending.isEmpty {
            start(account: account, companion: String(key.dropFirst(root.count)))
        }
    }

    func discard(companion: String) {
        guard let account = AccountLocalCache.accountID else { return }
        let key = prefix(account) + companion
        workers.removeValue(forKey: key)?.cancel()
        defaults.removeObject(forKey: key)
    }

    private func start(account: String, companion: String) {
        let key = prefix(account) + companion
        guard workers[key] == nil else { return }
        workers[key] = Task {
            defer { if !Task.isCancelled { workers[key] = nil } }
            var attempts = 0
            while !Task.isCancelled && AccountLocalCache.accountID == account {
                let batch = Array(read(key).pending.prefix(32))
                guard !batch.isEmpty else { return }
                do {
                    try await service.syncChatMessages(userId: account, companionId: companion, messages: batch)
                    guard !Task.isCancelled, AccountLocalCache.accountID == account else { return }
                    let sent = Set(batch.compactMap { $0["id"] })
                    var current = read(key)
                    current.pending.removeAll { sent.contains($0["id"] ?? "") }
                    current.acknowledged.formUnion(sent)
                    write(current, key: key)
                    attempts = 0
                } catch {
                    attempts += 1
                    guard attempts < 3 else { return }
                    try? await Task.sleep(for: .seconds(attempts * 2))
                }
            }
        }
    }
}
