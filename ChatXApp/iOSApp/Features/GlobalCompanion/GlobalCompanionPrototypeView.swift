import SwiftUI
import UIKit
import ImageIO
import CryptoKit
import AVFAudio
import Security
import Observation
import SwiftData
import PhotosUI
import AuthenticationServices
import StoreKit
import UserNotifications
import ChatXCore
import ChatXStorage
import ChatXNetworking
import ChatXIAP
import ChatXAudio

struct GlobalCompanionPrototypeRootView: View {
    @Environment(\.dependencyContainer) private var dependencies
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @State private var screen: VeloraScreen = .discover
    @State private var activeTab: VeloraTab = .discover
    @State private var returnPerson: ReturnPathPerson?
    @State private var showingCompanionCatalog = false
    @State private var chatReturnTab: VeloraTab = .discover
    /// Tab screens stay mounted once visited (like a native TabView), so
    /// switching tabs is a visibility flip instead of a full rebuild of
    /// the destination screen on the tap frame.
    @State private var visitedTabs: Set<VeloraTab> = [.discover]
    /// Bumped on account change so retained tab screens drop the previous
    /// account's in-memory state instead of carrying it across.
    @State private var tabSessionID = UUID()
    /// Bumped when the create wizard finishes or is backed out of, so the
    /// retained Create tab starts fresh next time instead of showing the
    /// completed draft. Switching tabs away and back keeps the draft.
    @State private var createSessionID = UUID()
    @State private var conversationIndex = ConversationIndex()
    @State private var selectedCompanion: CompanionProfile = CompanionProfile.officialDiscover[0]
    @State private var discoverAttribution: DiscoverAttribution?
    @State private var liveReturnTo: VeloraScreen = .discover
    /// Where a character card was opened from. The card used to always drop
    /// you on Discover when closed, which is wrong once chat can open it
    /// (owner request 2026-07-28: avatar in chat opens the card).
    @State private var detailReturnTo: VeloraScreen = .discover
    @State private var runtime = VeloraRuntimeState()
    @State private var proactive = ProactivePreferencesStore.shared
    @State private var proactiveInbox = ProactiveInbox.shared
    @State private var proactiveExplanationCompanionID: String?
    @State private var localCompanions: [CompanionProfile] =
        OfficialOverrideStore.officialRoster() + ((try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? [])

    private var localCompanionsForDisplay: [CompanionProfile] {
        let officialIDs = Set(CompanionProfile.officialDiscover.map(\.id))
        let publicAvatars = Dictionary(
            runtime.publicCompanions.map { ($0.id, $0.avatarURL) },
            uniquingKeysWith: { first, _ in first }
        )
        return localCompanions.filter { !$0.isUserCreated || !officialIDs.contains($0.id) }.map { profile in
            guard profile.isUserCreated, case let .published(_, publicID, _) = profile.publishState,
                  let avatarURL = publicAvatars[publicID], let url = URL(string: avatarURL),
                  url.scheme == "https", url.host != nil else { return profile }
            let needsAvatar: Bool
            switch profile.avatarSource {
            case .bundledAsset(let name):
                needsAvatar = CompanionImage.placeholderNames.contains(name)
            case .localImage(let fileName):
                let fileURL = CompanionAvatarStore().fileURL(for: fileName)
                needsAvatar = !FileManager.default.fileExists(atPath: fileURL.path)
            case .generatedImage(let urlString, _):
                needsAvatar = urlString.isEmpty
            }
            guard needsAvatar else { return profile }
            // Display-only substitution of the same avatar's public copy —
            // the saved stable ID still describes this image.
            return profile.withAvatar(
                .generatedImage(urlString: avatarURL, prompt: ""),
                remoteURL: avatarURL,
                referenceAssetID: profile.avatarReferenceAssetID
            )
        }
    }

    private var ownedPublicProfiles: [String: CompanionProfile] {
        Dictionary(localCompanions.compactMap { profile -> (String, CompanionProfile)? in
            guard profile.isUserCreated, case let .published(_, id, _) = profile.publishState else { return nil }
            return (id, profile)
        }, uniquingKeysWith: { first, _ in first })
    }

    private var serverCatalogProfiles: [CompanionProfile]? {
        guard let roles = runtime.visibleCatalogRoles else { return nil }
        let owned = ownedPublicProfiles
        return roles.map { $0.companion.catalogProfile(owned: owned[$0.companion.id]) }
    }

    private var companions: [CompanionProfile] {
        if let serverCatalogProfiles {
            return serverCatalogProfiles + localCompanions.filter {
                $0.isUserCreated && !$0.isPubliclyVisible && !$0.id.hasPrefix("pub-")
            }
        }
        // An owned creation already has a local card. Match its published ID;
        // unrelated public profiles may legitimately have the same name.
        let localPublicIDs = Set((localCompanions + CompanionProfile.officialDiscover).compactMap { companion -> String? in
            guard case let .published(_, publicID, _) = companion.publishState else { return nil }
            return publicID
        })
        let reportedIDs = ReportedCompanionStore.ids()
        let community = runtime.publicCompanions
            .filter { !$0.isOfficial && !localPublicIDs.contains($0.id) && !reportedIDs.contains($0.id) }
            .map(\.asProfile)
        return localCompanionsForDisplay + community
    }

    private func serverDiscoverCards(displayLocal: [CompanionProfile]) -> [DiscoverCardEntry]? {
        guard runtime.catalogSnapshot == nil, let feed = runtime.discoverFeed else { return nil }
        let officials = Dictionary(
            localCompanions.filter { $0.isOfficial && !$0.isUserCreated }.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let owned = Dictionary(displayLocal.compactMap { profile -> (String, CompanionProfile)? in
            guard profile.isUserCreated, case let .published(_, publicID, _) = profile.publishState else { return nil }
            return (publicID, profile)
        }, uniquingKeysWith: { first, _ in first })
        let blockedCreators = BlockedCreatorStore.ids()
        let reportedIDs = ReportedCompanionStore.ids()
        return feed.items.enumerated().compactMap { index, item in
            let profile: CompanionProfile
            if item.isOfficial {
                guard let official = officials[item.id], official.isPubliclyVisible else { return nil }
                profile = official
            } else {
                guard let community = item.companion, community.id == item.id, !community.isOfficial,
                      community.status == "published", !blockedCreators.contains(community.creatorId),
                      !reportedIDs.contains(community.id) else { return nil }
                profile = owned[item.id] ?? community.asProfile
            }
            return DiscoverCardEntry(
                profile: profile,
                attribution: DiscoverAttribution(feedID: feed.feedID, companionID: item.id, profileID: profile.id),
                reason: index < 4 ? item.reason : nil
            )
        }
    }
    /// One-time welcome-gift announcement (7-day Pro trial + 30 Energy).
    /// The "already shown" flag lives in the Keychain (like the gift grants
    /// themselves) so reinstalling the app doesn't re-show the popup.
    @State private var showWelcomeGift = false

    // Streaming saves each partial reply. Only observe those writes when the
    // inbox or its badge is on screen, then catch up once on return.
    private func conversationRequest(ids: [String]) -> ConversationIndex.Request? {
        guard showTabBar || screen == .live else { return nil }
        return ConversationIndex.Request(
            account: AccountLocalCache.localNamespaceID,
            ids: ids,
            historyRevision: runtime.historyRevision,
            inboxRevision: proactiveInbox.revision
        )
    }

    /// Everything the root body needs from the catalog, computed once per
    /// body pass. These used to be separate computed properties that the
    /// body (and the screens it builds) accessed repeatedly, so one tab
    /// switch re-mapped the whole catalog several times on the main
    /// thread before the first frame could render.
    private struct RootDerived {
        let companions: [CompanionProfile]
        let chatProfileCompanions: [CompanionProfile]
        let chatCompanions: [CompanionProfile]
        let serverCatalogProfiles: [CompanionProfile]?
        let serverCards: [DiscoverCardEntry]?
        let catalogAvatarFiles: [String: CatalogAvatarFile]
        let publicCompanionsByID: [String: PublicCompanionDTO]
        let serverSlots: [String: DiscoverFeedItem.Slot]
    }

    private func makeDerived() -> RootDerived {
        let owned = ownedPublicProfiles
        let roles = runtime.visibleCatalogRoles
        let serverProfiles = roles?.map { $0.companion.catalogProfile(owned: owned[$0.companion.id]) }
        let displayLocal = localCompanionsForDisplay
        let all: [CompanionProfile]
        if let serverProfiles {
            all = serverProfiles + localCompanions.filter {
                $0.isUserCreated && !$0.isPubliclyVisible && !$0.id.hasPrefix("pub-")
            }
        } else {
            let localPublicIDs = Set((localCompanions + CompanionProfile.officialDiscover).compactMap { companion -> String? in
                guard case let .published(_, publicID, _) = companion.publishState else { return nil }
                return publicID
            })
            let reportedIDs = ReportedCompanionStore.ids()
            let community = runtime.publicCompanions
                .filter { !$0.isOfficial && !localPublicIDs.contains($0.id) && !reportedIDs.contains($0.id) }
                .map(\.asProfile)
            all = displayLocal + community
        }
        let knownIDs = Set(all.map(\.id))
        let chatProfiles = all + proactive.chattedCompanions.filter {
            guard !knownIDs.contains($0.id) else { return false }
            if runtime.catalogSnapshot == nil { return true }
            return !$0.isOfficial && !$0.isPubliclyVisible && !$0.id.hasPrefix("pub-")
        }
        let chatKnownIDs = Set(chatProfiles.map(\.id))
        let archived = proactive.preferences?.inboxCompanions.compactMap { role -> CompanionProfile? in
            guard !chatKnownIDs.contains(role.id), let name = role.name else { return nil }
            return CompanionProfile(
                id: role.id, displayName: name, age: 0, subtitle: "", relationshipStyle: "", personalityTags: [], hobbies: [],
                systemPromptProfile: "", imageName: "avatar_placeholder", roomScene: "", voiceId: "",
                isOfficial: false, isUserCreated: false, isPremium: false
            )
        } ?? []
        let availableIDs = chatKnownIDs.union(archived.map(\.id))
        let historyOnly = runtime.catalogArchivedChats.filter { !availableIDs.contains($0.id) }
        let host = CompanionProfile.liveHost.id
        let liveIDs: Set<String> = [host, "pub-\(host)", "official-\(host)"]
        let chat = Self.uniqueChatCompanions(
            (chatProfiles + archived + historyOnly).filter { !liveIDs.contains($0.id) }
        )
        let avatarFiles = (roles ?? []).reduce(into: [String: CatalogAvatarFile]()) { files, role in
            let avatar = CatalogAvatarFile(url: role.avatarHash.flatMap { runtime.catalogSnapshot?.avatarFiles[$0] })
            files[role.companion.id] = avatar
            files["pub-\(role.companion.id)"] = avatar
            if role.companion.isOfficial { files["official-\(role.companion.id)"] = avatar }
            if let id = owned[role.companion.id]?.id { files[id] = avatar }
        }
        return RootDerived(
            companions: all,
            chatProfileCompanions: chatProfiles,
            chatCompanions: chat,
            serverCatalogProfiles: serverProfiles,
            serverCards: serverDiscoverCards(displayLocal: displayLocal),
            catalogAvatarFiles: avatarFiles,
            publicCompanionsByID: Dictionary(
                (roles?.map(\.companion) ?? runtime.publicCompanions).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            ),
            serverSlots: Dictionary(
                runtime.discoverFeed?.items.map { ($0.id, $0.slot) } ?? [],
                uniquingKeysWith: { first, _ in first }
            )
        )
    }

    var body: some View {
        let derived = makeDerived()
        let ids = derived.chatCompanions.map(\.id)
        let request = conversationRequest(ids: ids)
        navigation(derived, ids: ids, request: request)
        // Any upgrade-gated action a free user hits presents the paywall
        // directly, instead of only leaving a status-text hint.
        // Out of Energy is a different problem from being on the wrong plan —
        // the user already has the right tier and only needs to top up. It
        // used to route straight to the store, which was invisible while the
        // story space covered this root view: the voice simply never played
        // and no prompt ever appeared (owner report 2026-12-25). Now it is
        // an alert with a top-up action and a cancel that keeps text chat
        // going; StorySpaceHost presents the same alert over the space.
        .alert("Not enough Energy", isPresented: Binding(
            get: { runtime.outOfEnergyAlertPresented && !runtime.outOfEnergyAlertInSpace && screen != .creditsStore },
            set: { runtime.outOfEnergyAlertPresented = $0 }
        )) {
            Button("Top up Energy") { goTo(.creditsStore) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Top up Energy to keep using voice and photos. You can keep chatting in text without it.")
        }
        .onChange(of: runtime.upgradePromptCount) { _, _ in
            if screen != .paywall {
                goTo(.paywall)
            }
        }
        // Energy/account features signed out prompt sign-in, never a
        // top-up the guest wallet cannot hold.
        .alert("Sign in required", isPresented: Binding(
            get: { runtime.signInPromptPresented },
            set: { runtime.signInPromptPresented = $0 }
        )) {
            Button("Sign in with Apple") { goTo(.me) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Energy, voice and photos belong to your Velora account. Sign in with Apple to use them — your chats and characters on this device come with you.")
        }
    }

    private func rootScreens(_ derived: RootDerived, request: ConversationIndex.Request?) -> some View {
        let index = request?.account == conversationIndex.account
            ? conversationIndex : ConversationIndex(isLoading: request?.account != nil)
        return ZStack {
            // App-wide fallback base (checklist §0.1): deep velvet, same
            // ambient trio every screen paints for itself.
            VeloraRedesign.ambientBackground.ignoresSafeArea()
            VeloraRedesign.ambientTopGlow.ignoresSafeArea()
            VeloraRedesign.ambientMidGlow.ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    // Visited tab screens stay mounted and frozen while
                    // hidden (RetainedTabScreen), so a tab switch only
                    // flips visibility. Non-tab screens (detail, chat,
                    // live, ...) still build on demand above them.
                    if visitedTabs.contains(.discover) {
                        RetainedTabScreen(isVisible: isDiscoverVisible) {
                            discoverScreen(derived, index: index)
                        }
                        .equatable()
                        .id("discover-\(tabSessionID)")
                    }
                    if visitedTabs.contains(.chatlist) {
                        RetainedTabScreen(isVisible: screen == .chatlist) {
                            ChatListScreen(
                                companions: derived.chatCompanions,
                                index: index,
                                runtime: runtime,
                                onNavigate: goTo,
                                onSelectCompanion: { selectedCompanion = $0 }
                            )
                        }
                        .equatable()
                        .id("chatlist-\(tabSessionID)")
                    }
                    if visitedTabs.contains(.create) {
                        RetainedTabScreen(isVisible: screen == .createCompanion) {
                            CreateCompanionScreen(
                                runtime: runtime,
                                onBack: goBack,
                                onSave: saveCreatedCompanion
                            )
                        }
                        .equatable()
                        .id("create-\(tabSessionID)-\(createSessionID)")
                    }
                    if visitedTabs.contains(.me) {
                        RetainedTabScreen(isVisible: screen == .me) {
                            MeScreen(
                                runtime: runtime,
                                companions: derived.companions,
                                index: index,
                                unreadCount: index.unreadCount,
                                onNavigate: goTo,
                                onSelectCompanion: { selectedCompanion = $0 }
                            )
                        }
                        .equatable()
                        .id("me-\(tabSessionID)")
                    }
                    if !isTabScreen {
                        screenContent(index: index, derived: derived)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .swipeBack(
                enabled: !showTabBar && !showWelcomeGift && screen != .createCompanion && screen != .voiceCall,
                action: goBack
            )

            if showTabBar {
                RootTabBar(active: activeTab, unreadCount: index.unreadCount, onChange: handleTabChange)
            }

            if #unavailable(iOS 26.0), showWelcomeGift {
                WelcomeGiftCard(trialExpiresAt: runtime.trialExpiresAt, onDismiss: dismissWelcomeGift)
                    .zIndex(30)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        // The space must outlive the carousel, profile and chat that opened it.
        .modifier(StorySpacePresenter(runtime: runtime))
        .environment(\.catalogAvatarFiles, derived.catalogAvatarFiles)
        .preferredColorScheme(.dark)
        .alert("A gift for you", isPresented: nativeWelcomeGiftPresented) {
            Button("Start exploring", action: dismissWelcomeGift)
        } message: {
            Text(welcomeGiftMessage)
        }
    }

    private func rootWithCatalog(_ derived: RootDerived, request: ConversationIndex.Request?) -> some View {
        rootScreens(derived, request: request)
        .task(id: request) {
            if let request { await refreshConversations(request) }
        }
        .task {
            // One-time cleanup: a short-lived in-app language picker
            // (removed 2026-07-17) set an AppleLanguages override; clear it
            // so the iOS per-app language setting works normally. Only
            // touched when OUR marker key exists — the system picker also
            // writes AppleLanguages and must be left alone.
            if UserDefaults.standard.string(forKey: "velora.appLanguage") != nil {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                UserDefaults.standard.removeObject(forKey: "velora.appLanguage")
            }
            runtime.bind(container: dependencies, modelContext: modelContext)
            runtime.reloadCatalogArchivedChats(known: localCompanions + runtime.publicCompanions.map(\.asProfile))
            Task { await runtime.syncAdoptedDeletions() }
            async let publicFeed: Void = runtime.loadPublicCompanions(using: dependencies.creatorCompanionService)
            await runtime.refresh()
            Task { await runtime.loadCompanionStats() }
            migrateLegacyPrivateDataIfNeeded()
            VideoJobManager.shared.bootstrap()
            retireLocalDuplicatesOfNewOfficials()
            retireStaleAvatarOverridesForRebakedOfficials()
            retireRenAvatarOverride()
            loadUserCreatedCompanions()
            // Announce the new-user gift once, only while the trial is active —
            // silently granting it makes users take Pro for granted and feel
            // downgraded when the trial ends.
            if runtime.isTrialPro && !WelcomeGiftAnnouncement.wasShown {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                    showWelcomeGift = true
                }
            }
            await publicFeed
            returnPerson = await ReturnPathClient.fetch()
            if let deepest = returnPerson?.deepestCompanionID, !deepest.isEmpty {
                UserDefaults.standard.set(deepest, forKey: MemoryLayer.deepestDefaultsKey)
            }
            // Companions home (flagship carousel + chatted row + ranking) is
            // the landing screen whether or not a return person exists;
            // the chatted row simply hides when there is nobody yet.
            // Do not pop a profile or chat opened while the lookup was in flight.
            if returnPerson == nil, activeTab == .discover, screen == .discover {
                showingCompanionCatalog = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .didRestoreCompanions)) { _ in
            loadUserCreatedCompanions()
            // The open detail screen holds a value copy — refresh it so a
            // visibility flip is reflected immediately (chip + switch).
            if let refreshed = companions.first(where: { $0.id == selectedCompanion.id }) {
                selectedCompanion = refreshed
            }
        }
        // The cloud restore merges favourites into UserDefaults, but the
        // runtime already read that key at launch — on a reinstall it read an
        // empty set, so the restored hearts stayed invisible and the next
        // toggle wrote the empty set straight back over them (owner report
        // 2026-07-26). This notification had no listener at all.
        .onReceive(NotificationCenter.default.publisher(for: .didRestoreFavorites)) { _ in
            runtime.reloadSavedCompanionIDs()
        }
        .onChange(of: derived.serverCatalogProfiles) { previous, updated in
            guard let updated, let catalog = runtime.catalogSnapshot else { return }
            if let current = updated.first(where: { $0.id == selectedCompanion.id }) {
                selectedCompanion = current
            } else if screen == .detail {
                let wasCatalogRole = previous?.contains { $0.id == selectedCompanion.id } == true
                let publicationID: String? = if case let .published(_, id, _) = selectedCompanion.publishState { id } else { nil }
                if (wasCatalogRole || selectedCompanion.isOfficial || publicationID != nil),
                   !catalog.activeIDs.contains(publicationID ?? selectedCompanion.id) {
                    goBack()
                }
            }
        }
    }

    private func navigation(_ derived: RootDerived, ids: [String], request: ConversationIndex.Request?) -> some View {
        rootWithCatalog(derived, request: request)
        .onChange(of: proactiveInbox.pendingRoute, initial: true) { _, _ in openProactiveConversation() }
        .onChange(of: ids) { _, _ in openProactiveConversation() }
        .onChange(of: proactive.account) { _, _ in
            proactiveExplanationCompanionID = nil
            handleAccountChange()
            openProactiveConversation()
        }
        .onReceive(NotificationCenter.default.publisher(for: .didSignOutAccount)) { _ in
            handleAccountChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .didEnterGuestLocal)) { _ in
            handleAccountChange()
        }
        .onChange(of: screen) { _, screen in
            if screen != .chatconvo { proactiveExplanationCompanionID = nil }
            if let tab = VeloraTab(screen: screen), tab != .live {
                visitedTabs.insert(tab)
            }
        }
        .task(id: isDiscoverVisible) {
            // Wait for Discover to reopen before replacing an expired rotation.
            guard isDiscoverVisible, !runtime.isLoadingPublicCompanions,
                  let rotation = runtime.discoverFeed?.rotation, rotation.endsAt <= .now else { return }
            await runtime.loadPublicCompanions(using: dependencies.creatorCompanionService)
        }
        .onChange(of: runtime.presentedSpace?.id) { _, id in
            if id == nil { openProactiveConversation() }
        }
        .onChange(of: showWelcomeGift) { _, isShown in
            if !isShown { openProactiveConversation() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Replacing the feed while covered would discard the pages the user was browsing.
            guard phase == .active, !isDetailFromDiscover else { return }
            Task { await runtime.loadPublicCompanions(using: dependencies.creatorCompanionService) }
            Task { await runtime.syncAdoptedDeletions() }
        }
    }

    private func refreshConversations(_ request: ConversationIndex.Request) async {
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(request.account),
              let account = request.account else { return }
        let legacy = AccountLocalCache.claimLegacyOwnerIfNeeded()
        guard AccountLocalCache.isStillCurrent(account) else { return }
        let updated = await ConversationIndex.read(request, includeLegacy: legacy)
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(request.account),
              request.historyRevision == runtime.historyRevision,
              request.inboxRevision == proactiveInbox.revision else { return }
        conversationIndex = updated
    }

    private var nativeWelcomeGiftPresented: Binding<Bool> {
        Binding(get: {
            if #available(iOS 26.0, *) { return showWelcomeGift && runtime.presentedSpace == nil }
            return false
        }, set: { showWelcomeGift = $0 })
    }

    private var welcomeGiftMessage: String {
        var lines = [
            String(localized: "Welcome to Velora — enjoy these on us"),
            String(localized: "7-day Pro trial"),
            String(localized: "Everything unlocked — unlimited chat, voice, images & memory"),
            String(localized: "30 Energy"),
            String(localized: "Spend on photos & gifts")
        ]
        if let expiresAt = runtime.trialExpiresAt {
            lines.append(String(localized: "Trial ends \(expiresAt.formatted(date: .abbreviated, time: .omitted))"))
        }
        return lines.joined(separator: "\n")
    }

    private func dismissWelcomeGift() {
        WelcomeGiftAnnouncement.markShown()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) {
            showWelcomeGift = false
        }
    }

    private var isDiscoverVisible: Bool { screen == .discover }

    private var isDetailFromDiscover: Bool {
        screen == .detail && detailReturnTo == .discover && activeTab == .discover
    }

    /// Screens hosted by the retained tab layer. Live is excluded on
    /// purpose: leaving it must end the call (onDisappear), so it is
    /// built on demand like the other non-tab screens.
    private var isTabScreen: Bool {
        screen == .discover || screen == .chatlist || screen == .createCompanion || screen == .me
    }

    private static func homePortrait(for companion: CompanionProfile) -> UIImage? {
        if companion.id == "vivienne" || companion.flagship?.storyID == "vivienne_217",
           let url = Bundle.main.url(forResource: "vivienne-arrival", withExtension: "jpg"),
           let image = UIImage(contentsOfFile: url.path) {
            return image
        }
        if let seed = CompanionImage.seedAsset(for: companion) { return UIImage(named: seed) }
        return nil
    }

    /// "聊过的人" row data: recent chats first, with the return-path
    /// person pinned first carrying her note for today when she left one.
    private func homeChattedItems(_ derived: RootDerived, index: ConversationIndex) -> [HomeChattedItem] {
        let zh = Locale.current.language.languageCode?.identifier == "zh"
        var items: [HomeChattedItem] = derived.chatCompanions
            .filter { index.previews[$0.id] != nil }
            .sorted { (index.previews[$0.id]?.id ?? 0) > (index.previews[$1.id]?.id ?? 0) }
            .map { companion in
                let preview = index.previews[companion.id]
                let subtitle: String
                if let preview, preview.unread {
                    subtitle = zh ? "她留了话 · \(preview.time)" : "She left a note · \(preview.time)"
                } else if let preview, !preview.previewText.isEmpty {
                    subtitle = preview.time.isEmpty ? preview.previewText : "\(preview.previewText) · \(preview.time)"
                } else {
                    subtitle = preview?.time ?? ""
                }
                return HomeChattedItem(companion: companion, subtitle: subtitle, unread: preview?.unread ?? false)
            }
        if let returnPerson,
           let companion = derived.companions.first(where: { $0.id == returnPerson.companionID || $0.flagship?.storyID == returnPerson.companionID })
               ?? derived.chatCompanions.first(where: { $0.id == returnPerson.companionID }) {
            let note = returnPerson.today.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = note.lowercased()
            let isFallback = note.isEmpty || lower.contains("has not left a new note")
                || lower.contains("short reply is enough") || lower.contains("say one thing to")
            let subtitle = isFallback
                ? (zh ? "今天 · 她在" : "Today · she's here")
                : note
            items.removeAll { $0.companion.id == companion.id }
            items.insert(HomeChattedItem(companion: companion, subtitle: subtitle, unread: !isFallback), at: 0)
        }
        return items
    }

    private func discoverScreen(_ derived: RootDerived, index: ConversationIndex) -> some View {
        let offlineSeedIDs = Set(CompanionProfile.officialDiscover.prefix(4).map(\.id))
        let offlineProfiles = derived.companions.filter { !$0.isOfficial || offlineSeedIDs.contains($0.id) }
        return DiscoverScreen(
            runtime: runtime,
            companions: derived.serverCatalogProfiles ?? (runtime.legacyFeedUnavailable ? offlineProfiles : derived.companions),
            isLoadingCatalog: runtime.waitingForCatalogFirstPage,
            serverCards: derived.serverCards,
            serverRotation: runtime.discoverFeed?.rotation,
            companionStats: runtime.companionStats,
            publicCompanionsByID: derived.publicCompanionsByID,
            isPro: runtime.tier == .pro && !runtime.isTrialPro,
            energyBalance: runtime.coinBalance,
            /// Server slot per feed item id (hot/new/curated/ranked) — the
            /// redesign hero + showcase are grouped by slot. DiscoverCardEntry
            /// itself carries no slot, so the map travels alongside it.
            serverSlots: derived.serverSlots,
            isSaved: { runtime.isSaved($0) },
            onToggleSaved: { runtime.toggleSaved($0) },
            isVisible: isDiscoverVisible,
            trackVisibility: isDiscoverVisible && scenePhase == .active && !showWelcomeGift,
            nextPublicCursor: isDiscoverVisible && !runtime.isLoadingPublicCompanions ? runtime.nextPublicCursor : nil,
            publicPagingFailed: runtime.publicPagingFailed,
            refreshPublicFeed: {
                await runtime.loadPublicCompanions(using: dependencies.creatorCompanionService)
            },
            loadPublicPage: { cursor in
                await runtime.loadNextPublicPage(cursor, using: dependencies.creatorCompanionService)
            },
            onNavigate: goTo,
            onSelect: { card, destination in
                // The catalog lives on the renamed Companions tab.
                chatReturnTab = .discover
                selectedCompanion = card.profile
                discoverAttribution = card.attribution
                if let attribution = card.attribution {
                    runtime.recordDiscoverOpen(attribution)
                }
                goTo(destination)
            },
            onVisibleCards: { runtime.recordDiscoverImpressions($0) },
            onDeleteCompanion: deleteCompanion,
            isTodayHome: true,
            chattedItems: homeChattedItems(derived, index: index),
            onSelectChatted: { companion in
                selectedCompanion = companion
                chatReturnTab = .discover
                goTo(.chatconvo)
            },
            onAllChatted: {
                chatReturnTab = .chatlist
                visitedTabs.insert(.chatlist)
                goTo(.chatlist)
            }
        )
    }

    @ViewBuilder
    private func screenContent(index: ConversationIndex, derived: RootDerived) -> some View {
        switch screen {
        case .discover:
            EmptyView()
        case .detail:
            CharacterDetailScreen(
                companion: selectedCompanion,
                runtime: runtime,
                onNavigate: goTo,
                onBack: goBack,
                onUpdateCompanion: { updated, acceptance in
                    if updated.isOfficial && !updated.isUserCreated {
                        // Admin edit to a shipped official — the override
                        // itself is device-local (binary stays untouched),
                        // but a freshly regenerated avatar must be uploaded
                        // to the server FIRST so it has a real https URL.
                        // Before this fix the picked candidate was saved as
                        // a raw data: URI straight into UserDefaults — never
                        // touched the server at all — so it silently
                        // vanished on reinstall with nothing to recover
                        // (owner report 2026-07-24). Uploading also deletes
                        // the previous avatar server-side (delete_url), so
                        // regenerating no longer piles up stale files either.
                        let previousRemoteURL = companions.first(where: { $0.id == updated.id })?.remoteAvatarURL
                        OfficialOverrideStore.saveOverride(updated)
                        loadUserCreatedCompanions()
                        selectedCompanion = updated
                        if let b64 = veloraAvatarUploadB64(updated.avatarSource),
                           let account = AccountLocalCache.accountID {
                            Task {
                                do {
                                    let uploaded = try await ProactiveService().uploadAvatarWithAssetID(
                                        imageB64: b64,
                                        replacingURL: previousRemoteURL
                                    )
                                    let url = uploaded.url
                                    guard AccountLocalCache.isStillCurrent(account) else { return }
                                    let prompt: String
                                    if case .generatedImage(_, let p) = updated.avatarSource { prompt = p } else { prompt = "" }
                                    // Keep the generation-time stable ID when
                                    // there is one (it cites the registered
                                    // synthetic source); the upload ID only
                                    // fills in for avatars with no saved ID.
                                    let persisted = updated.withAvatar(
                                        .generatedImage(urlString: url, prompt: prompt),
                                        remoteURL: url,
                                        referenceAssetID: updated.avatarReferenceAssetID ?? uploaded.assetID
                                    )
                                    OfficialOverrideStore.saveOverride(persisted)
                                    loadUserCreatedCompanions()
                                    if selectedCompanion.id == persisted.id { selectedCompanion = persisted }
                                    // Uploading the file alone isn't enough — restore
                                    // (restoreOfficialAvatarOverrides) looks up the URL
                                    // by companion id in the server's `companions` table,
                                    // not by scanning uploaded files. Without this call
                                    // the file exists but nothing points restore at it,
                                    // so the new avatar STILL doesn't survive a reinstall
                                    // (owner report 2026-07-24, round 2 — the first fix
                                    // only handled the file, not this record).
                                    await PushNotificationManager.shared.syncCompanion(
                                        id: persisted.id,
                                        name: persisted.displayName,
                                        personality: persisted.systemPromptProfile,
                                        voiceId: persisted.voiceId,
                                        avatarUrl: url,
                                        visibility: "public",
                                        expectedAccount: account
                                    )
                                } catch {
                                    if AccountLocalCache.isStillCurrent(account) {
                                        runtime.statusMessage = String(localized: "Avatar saved on this device only — it may not survive a reinstall.")
                                    }
                                }
                            }
                        }
                    } else {
                        var userCreated = (try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? []
                        guard let idx = userCreated.firstIndex(where: { $0.id == updated.id }) else { return }
                        userCreated[idx] = updated
                        try? AccountLocalCache.profileStore().saveUserCreatedProfiles(userCreated)
                        loadUserCreatedCompanions()
                        selectedCompanion = updated
                        // Editing a published (or in-review) character must
                        // write back to the public record through review —
                        // otherwise the public pool keeps serving the old
                        // version forever (batch 3 self-check).
                        switch updated.publishState {
                        case .published, .pendingReview:
                            if let acceptance {
                                Task { await runtime.submitForPublication(updated, acceptance: acceptance) }
                            }
                        case .privateOnly, .rejected:
                            break
                        }
                    }
                },
                onDeleteCompanion: deleteCompanion
            )
        case .publicMarket:
            PublicCompanionMarketScreen(
                runtime: runtime,
                onBack: goBack,
                onSelect: { profile in
                    if runtime.catalogSnapshot != nil,
                       case let .published(_, id, _) = profile.publishState,
                       let owned = ownedPublicProfiles[id],
                       let canonical = derived.serverCatalogProfiles?.first(where: { $0.id == owned.id }) {
                        selectedCompanion = canonical
                    } else {
                        selectedCompanion = profile
                    }
                    goTo(.detail)
                }
            )
        case .createCompanion, .chatlist, .me:
            // Hosted by the retained tab layer in body.
            EmptyView()
        case .chatconvo:
            let profile = derived.chatProfileCompanions.first { $0.id == selectedCompanion.id }
            ChatConvoScreen(
                companion: profile ?? selectedCompanion,
                runtime: runtime,
                showProactiveExplanation: proactiveExplanationCompanionID == selectedCompanion.id,
                allowsChat: profile != nil,
                onNavigate: goTo,
                onBack: goBack,
                onSuccessfulUserMessage: { [attribution = discoverAttribution, companion = profile ?? selectedCompanion] account, turn in
                    runtime.recordDiscoverChatStart(profileID: companion.id, attribution: attribution)
                    recordCompletedChat(for: companion, account: account, turn: turn)
                }
            )
            .id([proactive.account ?? "", selectedCompanion.id, profile == nil ? "history" : "chat"])
        case .live:
            // Live always hosts Ivy — the single dedicated live girl (owner
            // decision 2026-07-16), regardless of which companion was selected.
            Live2DRoomScreen(
                companion: derived.serverCatalogProfiles?.first { $0.id == CompanionProfile.liveHost.id } ?? .liveHost,
                runtime: runtime, onBack: goBack, onNavigate: goTo,
                tabBar: VeloraTabBar(active: .live, unreadCount: index.unreadCount, onChange: handleTabChange)
            )
        case .voiceCall:
            VoiceCallScreen(companion: selectedCompanion, runtime: runtime, onBack: goBack, onNavigate: goTo)
        case .paywall, .subscription:
            PaywallScreen(
                runtime: runtime, onClose: goBack,
                onTopUp: { goTo(.creditsStore) }, showsCurrentPlan: screen == .subscription
            )
        case .creditsStore:
            CreditsStoreScreen(runtime: runtime, onBack: goBack)
        case .savedCompanions:
            SavedCompanionsScreen(
                companions: runtime.savedCompanions(from: derived.companions),
                onBack: goBack,
                onSelect: { companion in
                    selectedCompanion = companion
                    goTo(.detail)
                }
            )
        case .myCreations:
            MyCreationsScreen(
                companions: (derived.serverCatalogProfiles == nil ? derived.companions : localCompanions).filter(\.isUserCreated),
                onBack: goBack,
                onSelect: { companion in
                    selectedCompanion = companion
                    goTo(.detail)
                },
                onCreate: { goTo(.createCompanion) }
            )
        case .outfits:
            OutfitsScreen(runtime: runtime, companion: selectedCompanion, onBack: goBack)
        case .memory:
            MemoryCenterScreen(companion: selectedCompanion,
                               namespace: AccountLocalCache.memoryNamespace(for: selectedCompanion), onBack: goBack)
        case .notifications:
            NotificationsScreen(onBack: goBack)
        case .accountSettings:
            AccountSettingsScreen(runtime: runtime, onBack: goBack)
        case .profile:
            ProfileScreen(runtime: runtime, onBack: goBack)
        }
    }

    private var chatCompanions: [CompanionProfile] {
        let profiles = chatProfileCompanions
        let knownIDs = Set(profiles.map(\.id))
        let archived = proactive.preferences?.inboxCompanions.compactMap { role -> CompanionProfile? in
            guard !knownIDs.contains(role.id), let name = role.name else { return nil }
            return CompanionProfile(
                id: role.id, displayName: name, age: 0, subtitle: "", relationshipStyle: "", personalityTags: [], hobbies: [],
                systemPromptProfile: "", imageName: "avatar_placeholder", roomScene: "", voiceId: "",
                isOfficial: false, isUserCreated: false, isPremium: false
            )
        } ?? []
        let availableIDs = knownIDs.union(archived.map(\.id))
        let historyOnly = runtime.catalogArchivedChats.filter { !availableIDs.contains($0.id) }
        // The dedicated Live room keeps its own history, including legacy aliases.
        let host = CompanionProfile.liveHost.id
        let liveIDs: Set<String> = [host, "pub-\(host)", "official-\(host)"]
        return Self.uniqueChatCompanions(
            (profiles + archived + historyOnly).filter { !liveIDs.contains($0.id) }
        )
    }

    /// One row per chat id. A catalog profile keeps the real name when a
    /// restored stub reused the same public id with the id as its name.
    private static func uniqueChatCompanions(_ companions: [CompanionProfile]) -> [CompanionProfile] {
        var seen = Set<String>()
        return companions.filter { seen.insert($0.id).inserted }
    }

    private var chatProfileCompanions: [CompanionProfile] {
        let known = companions
        let ids = Set(known.map(\.id))
        return known + proactive.chattedCompanions.filter {
            guard !ids.contains($0.id) else { return false }
            if runtime.catalogSnapshot == nil { return true }
            return !$0.isOfficial && !$0.isPubliclyVisible && !$0.id.hasPrefix("pub-")
        }
    }

    private func openProactiveConversation() {
        guard runtime.presentedSpace == nil, !showWelcomeGift, let route = proactiveInbox.pendingRoute,
              route.account == BackendAuth.sessionUserID else { return }
        discoverAttribution = nil
        activeTab = .chatlist
        chatReturnTab = .chatlist
        visitedTabs.insert(.chatlist)
        if let companion = chatCompanions.first(where: { $0.id == route.companionID }) {
            proactiveInbox.consumeRoute()
            selectedCompanion = companion
            goTo(.chatconvo)
        } else {
            goTo(.chatlist)
        }
    }

    private func recordCompletedChat(for companion: CompanionProfile, account: String?, turn: ProactiveCompletedTurn) {
        guard let account, account == BackendAuth.sessionUserID else { return }
        if turn.replyToMessageID != nil { VeloraAnalytics.proactiveFollowUpChat() }
        Task {
            await proactive.recordCompletedChat(with: companion, turn: turn, expectedAccount: account)
            guard account == BackendAuth.sessionUserID, screen == .chatconvo,
                  selectedCompanion.id == companion.id,
                  proactive.markDefaultsExplained(for: companion.id) else { return }
            proactiveExplanationCompanionID = companion.id
        }
    }

    private var showTabBar: Bool {
        screen == .discover || screen == .chatlist || screen == .createCompanion || screen == .me
    }

    private func handleTabChange(_ tab: VeloraTab) {
        // Retained tab screens keep their focus state while hidden; drop
        // the keyboard explicitly so it cannot stay up over the new tab.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        discoverAttribution = nil
        if tab == .live {
            liveReturnTo = .discover
        }
        activeTab = tab
        visitedTabs.insert(tab)
        screen = tab.screen
        if tab == .discover { showingCompanionCatalog = false }
        if tab == .chatlist {
            Task { await runtime.syncAdoptedDeletions() }
        }
    }

    private func goTo(_ next: VeloraScreen) {
        // Energy packs credit the real account's wallet; signed out
        // there is nothing to top up, so prompt sign-in instead.
        if next == .creditsStore && AccountLocalCache.isGuestLocal {
            runtime.presentSignInPrompt()
            return
        }
        if next != .chatconvo && next != .detail {
            discoverAttribution = nil
        }
        if next == .live {
            liveReturnTo = screen
        }
        if next == .detail {
            detailReturnTo = screen
        }
        if next == .chatconvo && screen == .chatlist {
            chatReturnTab = .chatlist
        }
        screen = next
        // Navigating into a tab-bar screen (e.g. Me → Conversations tile →
        // chat list) must also move the tab highlight.
        if let tab = VeloraTab(screen: next) {
            activeTab = tab
        }
        VeloraAnalytics.screenViewed("\(next)")
    }

    private func goBack() {
        switch screen {
        case .detail:
            if detailReturnTo != .chatconvo { discoverAttribution = nil }
            screen = detailReturnTo
            if let tab = VeloraTab(screen: detailReturnTo) {
                activeTab = tab
            }
        case .createCompanion, .publicMarket:
            if screen == .createCompanion { createSessionID = UUID() }
            screen = .discover
            activeTab = .discover
            showingCompanionCatalog = false
        case .chatconvo:
            discoverAttribution = nil
            if chatReturnTab == .chatlist {
                screen = .chatlist
                activeTab = .chatlist
            } else {
                screen = .discover
                activeTab = .discover
                showingCompanionCatalog = false
            }
        case .live:
            screen = liveReturnTo
            if let tab = VeloraTab(screen: liveReturnTo) {
                activeTab = tab
            }
        case .memory:
            screen = .detail
        case .voiceCall, .paywall, .subscription, .creditsStore, .savedCompanions, .myCreations, .outfits, .notifications, .accountSettings, .profile:
            screen = activeTab.screen
        default:
            screen = .discover
            activeTab = .discover
            showingCompanionCatalog = false
        }
    }
}

private extension View {
    func swipeBack(enabled: Bool = true, action: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 16).onEnded { drag in
                let horizontal = drag.translation.width
                guard drag.startLocation.x <= 28,
                      horizontal >= 64, horizontal > abs(drag.translation.height) * 1.5 else { return }
                action()
            },
            including: enabled ? .all : .subviews
        )
    }
}

private struct DiscoverAttribution: Codable, Hashable {
    let feedID: String
    let companionID: String
    let profileID: String
}

private struct DiscoverChatAttribution: Codable {
    let card: DiscoverAttribution
    let openedAt: Date
    var lastReportedUTCDay: Int?
}

private struct DiscoverChatAttributionHistory: Codable {
    let accountID: String
    var entries: [String: DiscoverChatAttribution] = [:]

    private static let key = "velora.discover.chat-attribution"
    private static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    static func load(accountID: String, now: Date) -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              var history = try? JSONDecoder().decode(Self.self, from: data),
              history.accountID == accountID else { return Self(accountID: accountID) }
        history.entries = history.entries.filter { _, entry in
            let age = now.timeIntervalSince(entry.openedAt)
            return age >= 0 && age < lifetime
        }
        return history
    }

    mutating func save() {
        if entries.count > 96 {
            let keep = entries.sorted { $0.value.openedAt > $1.value.openedAt }.prefix(96)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

private struct DiscoverCardEntry: Identifiable {
    let profile: CompanionProfile
    var attribution: DiscoverAttribution?
    var reason: DiscoverFeedItem.Reason?

    var id: String { profile.id }
}

private struct DiscoverEventDelivery {
    let accountID: String
    let attribution: DiscoverAttribution
    let type: DiscoverFeedEvent.Kind
    let utcDay: Int?
}

private enum VeloraScreen {
    case discover
    case detail
    case publicMarket
    case createCompanion
    case chatlist
    case chatconvo
    case live
    case voiceCall
    case paywall
    case subscription
    case creditsStore
    case savedCompanions
    case myCreations
    case outfits
    case memory
    case notifications
    case accountSettings
    case profile
    case me
}

private extension GlobalCompanionPrototypeRootView {
    /// One-time, this device only: seven characters built through the Create
    /// flow before launch were folded into the compiled official roster
    /// (owner decision 2026-07-24). Their local "user-created" copies must be
    /// dropped or the same character would show twice — once as the new
    /// official, once as the stale local record.
    func retireLocalDuplicatesOfNewOfficials() {
        let flag = "velora.retiredLocalOfficialDuplicates.v1"
        guard AccountLocalCache.object(forLegacyKey: flag) as? Bool != true else { return }
        AccountLocalCache.set(true, forLegacyKey: flag)
        let newOfficialIds: Set<String> = [
            "28442626-EBFA-4D7F-859C-C8B8DE015775", "296D521D-ECDE-458A-8555-2374F6E6AFE6",
            "6CBCBADA-B528-46A2-8ADF-ADA7EB3B239C", "7071025B-0710-40E8-BB2E-3325118349C6",
            "989E22BD-F0C0-4F3B-8CEC-FD6833A7B787", "C9AB1AAC-97B3-4230-80E5-A4375732DB88",
            "FDCFBA96-7561-437D-8B1A-3F1FC45CFEBA"
        ]
        let store = AccountLocalCache.profileStore()
        guard let existing = try? store.loadUserCreatedProfiles() else { return }
        let kept = existing.filter { !newOfficialIds.contains($0.id) }
        guard kept.count != existing.count else { return }
        try? store.saveUserCreatedProfiles(kept)
    }

    /// One-time cleanup: lyra/felix/seraphine's regenerated avatars are now
    /// baked directly into the compiled bundle (Assets.xcassets), matching
    /// the 2026-07-24 fix. Any leftover local override from testing the
    /// restore pipeline earlier that day (some pointed at a now-deleted
    /// server file) would otherwise keep shadowing the correct compiled
    /// image forever, since an override always wins over the shipped
    /// default (owner report 2026-07-24: still saw an old image post-fix).
    func retireStaleAvatarOverridesForRebakedOfficials() {
        let flag = "velora.retiredStaleAvatarOverrides.v2"
        guard AccountLocalCache.object(forLegacyKey: flag) as? Bool != true else { return }
        AccountLocalCache.set(true, forLegacyKey: flag)
        for id in ["lyra", "felix", "seraphine", "elise"] {
            OfficialOverrideStore.removeOverride(id)
        }
    }

    /// Same problem, new instance (owner report 2026-08-07): regenerating Ren's
    /// avatar from the admin build wrote an override that shadowed his shipped
    /// anime portrait, and Regenerate had no way back — the peel button falls
    /// back to `companion.avatarSource`, which for an official IS the override.
    /// The compiled asset was never touched, so dropping the override restores
    /// the original. Separate flag from v2 on purpose: reusing that one would
    /// also re-wipe lyra/felix/seraphine/elise and take any legitimate later
    /// customisation of those with it.
    func retireRenAvatarOverride() {
        let flag = "velora.retiredRenAvatarOverride.v1"
        guard AccountLocalCache.object(forLegacyKey: flag) as? Bool != true else { return }
        AccountLocalCache.set(true, forLegacyKey: flag)
        OfficialOverrideStore.removeOverride("ren")
    }

    /// Identity changed (sign-in, sign-out, account switch, bootstrap
    /// resolving to a different account): drop every in-memory copy of the
    /// previous account's private data and reload under the new namespace.
    func handleAccountChange() {
        tabSessionID = UUID()
        createSessionID = UUID()
        visitedTabs = [.discover]
        if let tab = VeloraTab(screen: screen), tab != .live { visitedTabs.insert(tab) }
        conversationIndex = ConversationIndex()
        migrateLegacyPrivateDataIfNeeded()
        loadUserCreatedCompanions()
        runtime.accountDidChange()
        runtime.reloadCatalogArchivedChats(known: localCompanions)
        CompanionNicknameStore.shared.reloadForCurrentAccount()
        VideoJobManager.shared.scanAndResumeAll()
        if !companions.contains(where: { $0.id == selectedCompanion.id }) {
            selectedCompanion = CompanionProfile.officialDiscover[0]
            if screen == .detail || screen == .chatconvo || screen == .memory
                || screen == .outfits || screen == .voiceCall {
                screen = .discover
                activeTab = .discover
            }
        }
    }

    /// Rewrites pre-isolation SwiftData rows (memories keyed only by
    /// companion, generation records with no owner) into the claiming
    /// account's namespace. Rows already scoped to another account are
    /// never touched.
    func migrateLegacyPrivateDataIfNeeded() {
        let account = AccountLocalCache.localNamespaceID
        guard AccountLocalCache.claimLegacyOwnerIfNeeded() else { return }
        var changed = false
        let memories = (try? modelContext.fetch(FetchDescriptor<StoredMemoryItem>())) ?? []
        for item in memories where item.namespace.hasPrefix("velora.companion.") {
            item.namespace = "velora.account.\(account)."
                + String(item.namespace.dropFirst("velora.".count))
            changed = true
        }
        let images = (try? modelContext.fetch(FetchDescriptor<ImageGenerationRecord>())) ?? []
        for record in images where record.accountID.isEmpty {
            record.accountID = account
            changed = true
        }
        let videos = (try? modelContext.fetch(FetchDescriptor<VideoGenerationRecord>())) ?? []
        for record in videos where record.accountID.isEmpty {
            record.accountID = account
            changed = true
        }
        if changed { try? modelContext.save() }
    }

    func loadUserCreatedCompanions() {
        let userCreated = (try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? []
        // Drop catalog characters that an earlier restore saved as private
        // creations. Their id is the public pub- slug, and the stub name was
        // that same slug, which showed up as a second Odette or Emmeline.
        let kept = userCreated.filter { !$0.id.hasPrefix("pub-") }
        if kept.count != userCreated.count {
            try? AccountLocalCache.profileStore().saveUserCreatedProfiles(kept)
        }
        localCompanions = OfficialOverrideStore.officialRoster() + kept
    }

    func saveCreatedCompanion(_ draft: CompanionProfileDraft, acceptance: PublicationAcceptance?) {
        guard draft.visibility != "Public" || acceptance?.isCurrent == true else { return }
        var profile = CompanionProfile.privateCreated(from: draft)
        if AdminAccess.isAdmin {
            // Owner-created characters carry the official mark (owner request
            // 2026-07-16). Still stored as user-created so edit/delete work.
            profile = CompanionProfile(
                id: profile.id,
                displayName: profile.displayName,
                age: profile.age,
                subtitle: profile.subtitle,
                relationshipStyle: profile.relationshipStyle,
                personalityTags: profile.personalityTags,
                hobbies: profile.hobbies,
                systemPromptProfile: profile.systemPromptProfile,
                imageName: profile.imageName,
                avatarSource: profile.avatarSource,
                roomScene: profile.roomScene,
                voiceId: profile.voiceId,
                isOfficial: true,
                isUserCreated: true,
                isPremium: profile.isPremium,
                publishState: profile.publishState,
                remoteAvatarURL: profile.remoteAvatarURL,
                avatarReferenceAssetID: profile.avatarReferenceAssetID
            )
        }
        var userCreated = (try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? []
        userCreated.append(profile)
        try? AccountLocalCache.profileStore().saveUserCreatedProfiles(userCreated)
        loadUserCreatedCompanions()
        createSessionID = UUID()
        selectedCompanion = profile
        detailReturnTo = .discover
        screen = .detail
        activeTab = .discover
        VeloraAnalytics.companionCreated(id: profile.id, name: profile.displayName)
        VeloraAnalytics.setCompanionCount(companions.count)

        // Signed out the creation is device-local only; sign-in syncs
        // it under the real account (see syncMergedLocalAssets).
        guard let account = AccountLocalCache.accountID else { return }
        Task {
            await PushNotificationManager.shared.syncCompanion(
                id: profile.id,
                name: profile.displayName,
                personality: profile.systemPromptProfile,
                voiceId: profile.voiceId,
                visibility: profile.isPubliclyVisible ? "public" : "private",
                expectedAccount: account
            )
            if draft.visibility == "Public", let acceptance, AccountLocalCache.isStillCurrent(account) {
                // Public means IN THE CLOUD POOL, not a local badge (owner
                // rule, re-affirmed 2026-07-18 after this was found to be
                // display-only: creation never called submit, and the manual
                // publish panel was gated to private-only characters — so
                // "public" characters could never actually reach other users).
                await runtime.submitForPublication(profile, acceptance: acceptance)
            }
        }
    }

    func deleteCompanion(_ companion: CompanionProfile) {
        VeloraAnalytics.companionDeleted(id: companion.id)
        if companion.isOfficial && !companion.isUserCreated {
            // Admin "delete" of a shipped official only hides it on this
            // device — the binary roster can't actually be mutated.
            OfficialOverrideStore.hide(companion.id)
        } else {
            var userCreated = (try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? []
            userCreated.removeAll { $0.id == companion.id }
            try? AccountLocalCache.profileStore().saveUserCreatedProfiles(userCreated)
        }
        loadUserCreatedCompanions()
        if selectedCompanion.id == companion.id {
            selectedCompanion = companions.first ?? selectedCompanion
        }
    }
}

@MainActor
@Observable
private final class VeloraRuntimeState {
    private var container: DependencyContainer?
    private var modelContext: ModelContext?
    private let appEntitlements = AppEntitlements.shared
    private(set) var presentedSpace: StorySpaceDestination?

    func openSpace(_ companion: CompanionProfile, account: String, entry: SharedStoryPilot.Entry) {
        let pilot = SharedStoryPilot.shared
        guard presentedSpace == nil, pilot.canPlay(companion, account: account) else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        pilot.open(companion, account: account, entry: entry)
        presentedSpace = StorySpaceDestination(account: account, companion: companion)
    }

    /// Remote episodes open through the same root presenter as the
    /// bundled space — never a fullScreenCover owned by the entry
    /// list, which an entry refresh could dismiss mid-episode.
    func openRemoteSpace(_ companion: CompanionProfile, account: String,
                         summary: SpaceEpisodeSummary) {
        guard presentedSpace == nil,
              SharedStoryPilot.shared.canPlay(companion, account: account),
              summary.flagshipRole == companion.flagship else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        presentedSpace = StorySpaceDestination(account: account, companion: companion,
                                               remoteSummary: summary)
    }

    // Switch in place. A delayed callback from the old episode cannot replace
    // another user's story, reopen a closed player or dismiss the new route.
    func seriesLink(for route: StorySpaceDestination) -> SpaceSeriesLink {
        SpaceSeriesLink(account: route.account, current: route.remoteSummary?.episodeId) { [weak self] next in
            guard let self, presentedSpace?.id == route.id,
                  let role = route.companion.flagship,
                  AccountLocalCache.isStillCurrent(route.account) else { return }
            let pilot = SharedStoryPilot.shared
            if let next {
                guard next.isListable, next.flagshipRole == role else { return }
                if let chapter = SpaceRelationship.Chapter(role: role, episodeID: next.episodeId),
                   !pilot.visible(chapter, account: route.account, chat: false) { return }
            } else {
                pilot.open(route.companion, account: route.account, entry: .profile)
            }
            stopSpeaking()
            presentedSpace = StorySpaceDestination(account: route.account, companion: route.companion,
                                                   remoteSummary: next)
        }
    }

    // A late close from an older view must never pop a newly opened space.
    func closeSpace(id: UUID) {
        guard SpacePresentationRoute.shouldClose(currentID: presentedSpace?.id,
                                                closingID: id) else { return }
        presentedSpace = nil
        stopSpeaking()
    }

    // Preference hydration can happen after the correct session is already active.
    func reconcileSpaceOwner() {
        if let route = presentedSpace, !AccountLocalCache.isStillCurrent(route.account) {
            closeSpace(id: route.id)
        }
    }

    var tier: Tier = .free
    /// False until the server has actually answered once. `tier` starts at
    /// .free, so gating on it before that treats a Pro user as free — which
    /// silently refused the auto-greeting for anyone past the free daily
    /// count, with no sound and no caption (owner report 2026-07-27).
    private var hasLoadedEntitlements = false
    var coinBalance: Int = 0
    var statusMessage: String?
    private(set) var publicationReviewErrors: [String: String] = [:]
    /// Incremented whenever a free user hits an upgrade-gated action; the
    /// root view observes it and presents the paywall. A counter (not a Bool)
    /// so repeated hits re-trigger even if the user dismissed the paywall.
    var upgradePromptCount = 0
    var chatLimitNotice: (owner: String, until: Date)?
    var chatReset: Date? {
        guard let notice = chatLimitNotice, notice.owner == AccountLocalCache.localNamespaceID,
              tier == .free, notice.until > .now else { return nil }
        return notice.until
    }
    /// Incremented when an action is blocked purely by an empty Energy wallet
    /// (as opposed to the wrong tier). The root view routes this to the Energy
    /// store — running out mid-call used to leave nothing but the English
    /// string "Not enough Energy." with no way to act on it (owner report
    /// 2026-07-28).
    var topUpPromptCount = 0
    /// Drives the out-of-Energy alert (root view, or StorySpaceHost while
    /// the space covers the root). Set by every Energy-blocked action so
    /// none of them fail silently.
    var outOfEnergyAlertPresented = false
    /// Signed-out Energy/account action: root presents the sign-in
    /// alert. Never route a guest to the Energy store — there is no
    /// guest wallet to top up.
    var signInPromptPresented = false

    func presentSignInPrompt() {
        statusMessage = String(localized: "Sign in with Apple to use Energy, voice and photos.")
        signInPromptPresented = true
    }

    /// Energy belongs to the real account. Signed out, every Energy
    /// action stops here with a sign-in prompt instead of a paywall or
    /// a fake top-up. `prompt: false` for autoplay paths that must not
    /// throw an alert over the story space.
    func requireSignedInForEnergy(prompt: Bool = true) -> Bool {
        guard AccountLocalCache.isGuestLocal else { return true }
        if prompt {
            presentSignInPrompt()
        } else {
            statusMessage = String(localized: "Sign in with Apple to use Energy, voice and photos.")
        }
        return false
    }
    /// True while the story space is on screen; the host presents the
    /// alert there and the root must not also try behind the cover.
    var outOfEnergyAlertInSpace = false

    func presentOutOfEnergyAlert() {
        // A backend Energy rejection signed out means sign-in, not a
        // top-up: guest-local has no wallet.
        guard !AccountLocalCache.isGuestLocal else {
            presentSignInPrompt()
            return
        }
        statusMessage = String(localized: "Not enough Energy.")
        topUpPromptCount += 1
        outOfEnergyAlertPresented = true
    }

    /// Backend Energy rejections that arrive as errors rather than a
    /// pre-flight balance check (stale balance, server-side charge).
    func isInsufficientEnergyError(_ error: Error) -> Bool {
        // Backend Energy rejection signed out routes through the same
        // alert path, which converts it to the sign-in prompt.
        if case BackendSessionError.guestNotSupported = error { return true }
        if case ImageError.insufficientEnergy = error { return true }
        if case TTSError.httpError(402) = error { return true }
        if case LLMError.httpError(402) = error { return true }
        if case VideoError.httpError(402) = error { return true }
        return false
    }
    /// True while the tier is .pro only because of the new-user free trial
    /// (no paid subscription) — upsell entries stay visible for these users.
    var isTrialPro = false
    private var storeProducts: [String: IAPProduct] = [:]
    private var isLoadingStoreProducts = false
    /// One-shot per session: fires the paid-only cloud restore the moment a
    /// paying Pro is detected (covers mid-session upgrades without relaunch).
    private var paidRestoreTriggered = false
    /// Trial end date, for the welcome-gift sheet and expiry messaging.
    var trialExpiresAt: Date?
    /// Paid subscription period end (renewal/expiry), for My
    /// Subscription status. Nil when unknown — never guessed.
    var subscriptionExpiresAt: Date?
    var isPurchasing = false
    var isStreaming = false
    var isGeneratingImage = false
    var isSubmittingVideo = false
    var lastGeneratedImageURL: URL?
    /// The companion `lastGeneratedImageURL` was generated for — the media
    /// panel shows the image ONLY on that companion's page. Without this the
    /// URL is global and a previous generation leaked onto every other
    /// companion's detail screen (owner bug 2026-07-19).
    var lastGeneratedImageCompanionId: String?
    var lastVideoJobId: String?
    var lastVideoRecordId: UUID?
    var savedCompanionIDs: Set<String> = []
    static let catalogStore: CompanionCatalogStore = {
        let base = URL.applicationSupportDirectory.appendingPathComponent("VeloraPublicCatalog", isDirectory: true)
        return CompanionCatalogStore(directory: base) { data in
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }()
    private(set) var catalogSnapshot = VeloraRuntimeState.catalogStore.cachedSnapshot() {
        didSet { filteredRoles = nil }
    }
    @ObservationIgnored private var filteredRoles: [CompanionCatalogRole]?
    private var catalogIsStarting = true
    private var catalogFilterRevision = 0 {
        didSet { filteredRoles = nil }
    }
    private(set) var legacyFeedUnavailable = false
    var waitingForCatalogFirstPage: Bool {
        catalogIsStarting && (catalogSnapshot?.roles.isEmpty ?? true) && catalogSnapshot?.activeIDs.isEmpty != true
    }
    private(set) var catalogArchivedChats: [CompanionProfile] = []
    @ObservationIgnored private var catalogRequestInFlight = false
    @ObservationIgnored private var catalogRouteUnavailable = false
    private(set) var publicCompanions = PublicCompanionCache.load()

    var visibleCatalogRoles: [CompanionCatalogRole]? {
        guard let snapshot = catalogSnapshot else { return nil }
        _ = catalogFilterRevision
        if let filteredRoles { return filteredRoles }
        let reported = ReportedCompanionStore.ids()
        let blocked = BlockedCreatorStore.ids()
        let visible = snapshot.roles.filter { !reported.contains($0.companion.id) && !blocked.contains($0.companion.creatorId) }
        filteredRoles = visible
        return visible
    }

    var marketCompanions: [PublicCompanionDTO] {
        visibleCatalogRoles?.map(\.companion).filter { !$0.isOfficial } ?? publicCompanions
    }

    private(set) var discoverFeed: DiscoverFeedSnapshot?
    var isLoadingPublicCompanions = false
    private(set) var nextPublicCursor: String?
    private(set) var publicPagingFailed = false
    private var publicFeedRequest = UUID()
    private var isLoadingNextPublicPage = false
    private var fetchedPublicCompanions: [PublicCompanionDTO] = []
    @ObservationIgnored private var discoverFeedAccountID: String?
    @ObservationIgnored private var impressionFeedID: String?
    @ObservationIgnored private var seenDiscoverImpressions: Set<String> = []
    @ObservationIgnored private var pendingDiscoverEvents: [DiscoverEventDelivery] = []
    @ObservationIgnored private var discoverEventsInFlight: [DiscoverEventDelivery] = []
    @ObservationIgnored private var discoverEventTask: Task<Void, Never>?
    /// Server-side social-proof counters keyed by companion id (owner
    /// request 2026-07-17): likes + distinct users who chatted. Cards hide
    /// numbers below the display threshold.
    var companionStats: [String: CompanionStat] = [:]
    private var serverQuota: BackendQuotaSnapshot?
    private let proactiveService = ProactiveService()

    var tierDisplayName: String {
        switch tier {
        case .free: return String(localized: "Free")
        case .pro: return "Pro"
        }
    }

    var planBadgeText: String {
        isTrialPro ? String(localized: "Pro Trial") : String(localized: "\(tierDisplayName) Plan")
    }

    /// Live mouth-sync amplitude from whatever the TTS service is playing right now.
    var ttsAmplitude: Float { container?.ttsService.currentAmplitude ?? 0 }

    func bind(container: DependencyContainer, modelContext: ModelContext) {
        self.modelContext = modelContext
        if self.container == nil {
            self.container = container
            appEntitlements.bind(to: container.iapService, billing: container.billingService)
        }
        savedCompanionIDs = loadSavedCompanionIDs()
    }

    func loadCompanionStats() async {
        let account = AccountLocalCache.accountID
        guard let stats = try? await proactiveService.fetchCompanionStats(),
              AccountLocalCache.isStillCurrent(account) else { return }
        companionStats = Dictionary(uniqueKeysWithValues: stats.map { ($0.companion_id, $0) })
    }

    func refresh() async {
        guard let container else { return }
        // Bind the refresh to the identity that started it: a balance/tier
        // response for account A must never overwrite account B's (or
        // guest-local's) UI after a switch. Nil is the guest identity.
        let startAccount = AccountLocalCache.accountID
        func stillCurrent() -> Bool {
            AccountLocalCache.accountID == startAccount
        }
        await loadStoreProductsIfNeeded()
        guard stillCurrent() else { return }
        if startAccount == nil, container.billingService != nil {
            // Signed out: tier from StoreKit (a signed-out subscription
            // is real), Energy 0, no wallet/quota calls, no trial.
            let ents = await container.iapService.entitlements()
            guard stillCurrent() else { return }
            tier = ents.tier
            hasLoadedEntitlements = true
            isTrialPro = false
            trialExpiresAt = nil
            subscriptionExpiresAt = ents.renewalDate
            coinBalance = 0
            serverQuota = nil
            VeloraAnalytics.setUserTier(tier.rawValue)
            return
        }
        if let billing = container.billingService {
            do {
                let account = try await Self.withSessionRetry {
                    try await billing.account()
                }
                guard stillCurrent() else { return }
                tier = Tier.fromServer(account.tier)
                hasLoadedEntitlements = true
                coinBalance = account.energyBalance
                trialExpiresAt = Self.parseServerDate(account.trialExpiresAt)
                subscriptionExpiresAt = Self.parseServerDate(account.subscriptionExpiresAt)
                isTrialPro = tier == .pro && trialExpiresAt.map { $0 > .now } == true
                let quota = try? await billing.quota()
                guard stillCurrent() else { return }
                serverQuota = quota
            } catch {
                // Deliberately NOT downgrading to .free here. The account call
                // fails for transient reasons too — most often at launch, when
                // this refresh wins the race against the session bootstrap and
                // there is no bearer token yet. Resetting the tier on that
                // failure made a paying/trial Pro look free for the rest of the
                // session, which is what put the Live page into a paywall loop
                // (owner report 2026-07-25). Keep the last known entitlement
                // and let the next refresh correct it.
                if stillCurrent() { statusMessage = nil }
            }
        } else {
            let ents = await container.iapService.entitlements()
            guard stillCurrent() else { return }
            tier = ents.tier
            isTrialPro = ents.tier == .pro
                && ents.activeSubscriptionId == nil
                && (ents.plusTrialExpiresAt ?? .distantPast) > .now
            trialExpiresAt = ents.plusTrialExpiresAt
            subscriptionExpiresAt = ents.renewalDate
            let balance = await container.iapService.packBalance(for: IAPProductCatalog.coinBucket)
            guard stillCurrent() else { return }
            coinBalance = balance
        }
        VeloraAnalytics.setUserTier(tier.rawValue)

        // 云端找回给所有 Pro，含试用（老板拍板 2026-07-26，推翻 07-21 的
        // 「仅付费」规则）。启动时的找回在 App 入口调；这里兜住"用着用着
        // 变成 Pro"的当场找回，不用重启。restoreByDeviceId 内部有闸门 +
        // 幂等去重，多喊一次无害。
        if tier == .pro && !paidRestoreTriggered && AccountLocalCache.accountID != nil {
            paidRestoreTriggered = true
            Task { await AppleAuthManager.shared.restoreByDeviceId() }
        }
    }

    private func loadStoreProductsIfNeeded() async {
        guard let container, storeProducts.isEmpty, !isLoadingStoreProducts else { return }
        let account = AccountLocalCache.accountID
        isLoadingStoreProducts = true
        defer { isLoadingStoreProducts = false }
        do {
            let products = try await container.iapService.products()
            // Intro-offer eligibility is per Apple Account: products loaded
            // for the previous identity must not repopulate the cache that
            // accountDidChange just cleared for the new one.
            guard AccountLocalCache.isStillCurrent(account) else { return }
            guard !products.isEmpty else {
                print("[IAP] App Store returned no configured products.")
                return
            }
            storeProducts = Dictionary(uniqueKeysWithValues: products.map { ($0.id, $0) })
        } catch {
            print("[IAP] Product catalog could not be loaded: \(error)")
        }
    }

    /// Runs a billing call, and if it fails while no usable session exists yet,
    /// establishes one from the device id and tries once more. The built-in 401
    /// retry can't cover this case: it re-bootstraps from a stored installation
    /// id that only gets written by a *previous* successful bootstrap, so the
    /// very first call of a launch had nothing to recover from.
    private static func withSessionRetry<T>(_ work: () async throws -> T) async throws -> T {
        do {
            return try await work()
        } catch {
            guard let installationID = UUID(uuidString: PushNotificationManager.userId) else { throw error }
            let result = try await BackendSession.shared.bootstrap(installationID: installationID)
            // Signed out there is no session to establish; the account
            // call that failed stays failed as guestNotSupported.
            if case .guestLocal = result { throw BackendSessionError.guestNotSupported }
            return try await work()
        }
    }

    /// The Gateway sends fractional seconds ("...:28.408Z"). A default
    /// ISO8601DateFormatter rejects those, so the trial expiry silently parsed
    /// as nil and every trial looked inactive.
    private static func parseServerDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: raw) { return date }
        return ISO8601DateFormatter().date(from: raw)
    }

    func displayPrice(for productId: String) -> String? {
        storeProducts[productId]?.displayPrice
    }

    func priceValue(for productId: String) -> Decimal? {
        storeProducts[productId]?.price
    }

    func isStoreProductAvailable(_ productId: String) -> Bool {
        storeProducts[productId] != nil
    }

    /// Leading sentence of the paywall's renewal terms when the product has a
    /// free trial configured in App Store Connect. Empty when it has none, so
    /// the screen never promises a trial that does not exist.
    func introductoryTrialDescription(for productId: String) -> String {
        guard let period = storeProducts[productId]?.introductoryTrialPeriod else { return "" }
        // String(localized:) on a literal is a real String Catalog lookup (same
        // mechanism as Text(LocalizedStringKey:)); %@ keeps the trial length
        // (e.g. "7 days", supplied by StoreKit, not itself translatable) out of
        // the translated sentence structure.
        let template = String(localized: "Includes a %@ free trial; you are not charged until it ends.")
        return String(format: template, period)
    }


    func purchase(productId: String) async -> Bool {
        guard let container else { return false }
        let account = AccountLocalCache.accountID
        // Subscriptions may be bought signed out (transaction identity
        // owns them until sign-in). Energy packs credit a wallet that
        // only exists on the real account, so they prompt sign-in
        // instead of selling balance the guest cannot see or spend.
        let isSubscription = productId == IAPProductCatalog.proMonthly
            || productId == IAPProductCatalog.proYearly
        if account == nil && !isSubscription {
            presentSignInPrompt()
            return false
        }
        if !isStoreProductAvailable(productId) {
            await loadStoreProductsIfNeeded()
        }
        guard isStoreProductAvailable(productId) else {
            statusMessage = String(localized: "The App Store product is still loading. Please try again shortly.")
            return false
        }
        // The product load above is an await: if the account switched
        // meanwhile, this tap belonged to the previous account — do not
        // start a purchase under the new session.
        guard AccountLocalCache.isStillCurrent(account) else { return false }
        isPurchasing = true
        defer { isPurchasing = false }
        // Bind the receipt to the buying account for the whole flow
        // (callback, sync, queueing), so a switch during the StoreKit
        // sheet cannot credit or tag it under the next account.
        appEntitlements.beginPurchase(account: account)
        defer { appEntitlements.endPurchase() }
        do {
            VeloraAnalytics.purchaseStep(product: productId, step: "requested")
            let result = try await container.iapService.purchase(productId: productId)
            switch result {
            case .success(let transaction):
                let verified = await appEntitlements.sync(transaction: transaction, initiatingAccount: .some(account))
                await refresh()
                guard AccountLocalCache.isStillCurrent(account) else { return verified }
                if verified {
                    VeloraAnalytics.verifiedCheckout(transaction)
                    statusMessage = transaction.environment == .sandbox
                        ? String(localized: "Sandbox purchase verified.")
                        : String(localized: "Purchase complete.")
                    return true
                }
                VeloraAnalytics.purchaseStep(product: productId, step: "sync_pending")
                statusMessage = verificationMessage(for: transaction.environment)
                return false
            case .userCancelled:
                VeloraAnalytics.purchaseStep(product: productId, step: "cancelled")
                statusMessage = String(localized: "Purchase cancelled.")
                return false
            case .pending:
                VeloraAnalytics.purchaseStep(product: productId, step: "pending")
                statusMessage = String(localized: "Purchase pending approval.")
                return false
            case .verificationFailed:
                VeloraAnalytics.purchaseStep(product: productId, step: "verification_failed")
                statusMessage = String(localized: "Purchase verification failed.")
                return false
            case .productUnavailable:
                VeloraAnalytics.purchaseStep(product: productId, step: "unavailable")
                statusMessage = String(localized: "This item isn't available from the App Store right now. Please try again later.")
                return false
            }
        } catch {
            VeloraAnalytics.purchaseStep(product: productId, step: "failed")
            statusMessage = String(localized: "Purchase failed: \(error.localizedDescription)")
            return false
        }
    }

    private func verificationMessage(for environment: StoreTransactionEnvironment) -> String {
        switch environment {
        case .xcode:
            return String(localized: "Local StoreKit test completed. It is not an App Store subscription.")
        case .sandbox:
            return String(localized: "Sandbox purchase received. Verification did not complete.")
        case .production, .unknown:
            return String(localized: "Purchase received. Verification did not complete.")
        }
    }

    func restorePurchases() async {
        guard let container else { return }
        let account = AccountLocalCache.accountID
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            try await container.iapService.restore()
            let didVerify = await appEntitlements.reconcile()
            await refresh()
            guard AccountLocalCache.isStillCurrent(account) else { return }
            VeloraAnalytics.restoreResult(verified: didVerify)
            statusMessage = didVerify
                ? String(localized: "Purchases restored.")
                : String(localized: "Restore completed, but purchase verification is pending. We'll retry automatically.")
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Restore failed: \(error.localizedDescription)")
            }
        }
    }

    func isSaved(_ companion: CompanionProfile) -> Bool {
        savedCompanionIDs.contains(companion.id)
    }

    func toggleSaved(_ companion: CompanionProfile) {
        let nowLiked: Bool
        if savedCompanionIDs.contains(companion.id) {
            savedCompanionIDs.remove(companion.id)
            nowLiked = false
        } else {
            savedCompanionIDs.insert(companion.id)
            nowLiked = true
        }
        saveSavedCompanionIDs()
        reportLike(companion: companion, liked: nowLiked)
    }

    /// Push the like to the server. This doubles as the FAVORITES store: the
    /// per-user like rows are what "My Favorites" is restored from after a
    /// reinstall (owner 2026-07-19 — the list used to be local-only and lost).
    /// So it fires for EVERY character now, not just officials; the public
    /// like COUNT is still only shown for officials (user-created counts stay
    /// hidden), but the row must exist so the favorite can be restored.
    private func reportLike(companion: CompanionProfile, liked: Bool) {
        // Signed out the favorite is device-local only; sign-in uploads
        // the merged list under the real account.
        guard let account = AccountLocalCache.accountID else { return }
        if companion.isOfficial {
            let current = companionStats[companion.id]
            // Optimistic local bump so the card updates immediately.
            companionStats[companion.id] = CompanionStat(
                companion_id: companion.id,
                likes: max(0, (current?.likes ?? 0) + (liked ? 1 : -1)),
                users: current?.users ?? 0
            )
        }
        Task {
            try? await proactiveService.setCompanionLiked(
                userId: account,
                companionId: companion.id,
                liked: liked
            )
        }
    }

    /// Record this device as a user of the companion, once per companion —
    /// the server also dedupes per user, this just avoids repeat requests.
    /// Fires for official seeds (social-proof counts) AND public-pool
    /// characters adopted from other creators (id carries the "pub-" prefix):
    /// that usage row is what lets a delisted character keep serving its
    /// existing users (owner policy 2026-07-19). The user's OWN creations are
    /// skipped — they own it, they aren't "adopting" it.
    private func reportUsageOnce(companion: CompanionProfile) {
        guard companion.isOfficial || companion.id.hasPrefix("pub-") else { return }
        // Signed out nothing reports, and the companion stays unmarked
        // so the first signed-in chat reports it under the real account.
        guard let account = AccountLocalCache.accountID else { return }
        let key = "velora.usageReportedCompanionIds"
        var reported = Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
        guard !reported.contains(companion.id) else { return }
        reported.insert(companion.id)
        AccountLocalCache.set(Array(reported).sorted(), forLegacyKey: key)
        Task {
            do {
                try await proactiveService.reportCompanionUsed(
                    userId: account,
                    companionId: companion.id
                )
                await loadCompanionStats()
            } catch {
                // Roll back only in the namespace that recorded it; after a
                // switch this key belongs to the next account.
                guard AccountLocalCache.isStillCurrent(account) else { return }
                var saved = Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
                saved.remove(companion.id)
                AccountLocalCache.set(Array(saved).sorted(), forLegacyKey: key)
            }
        }
    }

    func savedCompanions(from companions: [CompanionProfile]) -> [CompanionProfile] {
        companions.filter { savedCompanionIDs.contains($0.id) }
    }

    func loadPublicCompanions(using service: (any CreatorCompanionService)? = nil) async {
        if await refreshPublicCatalog() { return }
        guard let service = service ?? container?.creatorCompanionService else { return }
        let account = AccountLocalCache.accountID
        let request = UUID()
        publicFeedRequest = request
        isLoadingPublicCompanions = true
        isLoadingNextPublicPage = false
        publicPagingFailed = false
        defer {
            if publicFeedRequest == request { isLoadingPublicCompanions = false }
        }
        do {
            let page = try await Self.withDiscoverSession {
                try await service.initialDiscoverPage(limit: PublicCompanionCache.pageSize)
            }
            guard publicFeedRequest == request, !Task.isCancelled,
                  AccountLocalCache.isStillCurrent(account) else { return }
            legacyFeedUnavailable = false
            fetchedPublicCompanions = []
            switch page {
            case .server(let page):
                discoverFeedAccountID = BackendAuth.sessionUserID
                applyDiscoverSnapshot(DiscoverFeedSnapshot(page: page))
            case .legacy(let page):
                discoverFeedAccountID = nil
                discoverFeed = nil
                applyPublicPage(page)
            }
        } catch {
            if publicFeedRequest == request && !Task.isCancelled {
                legacyFeedUnavailable = true
            }
            // The cached feed is already displayed. A failed refresh leaves it in place.
        }
    }

    private func refreshPublicCatalog() async -> Bool {
        guard !catalogRouteUnavailable else { return catalogSnapshot != nil }
        guard !catalogRequestInFlight else { return true }
        catalogRequestInFlight = true
        defer {
            catalogIsStarting = false
            catalogRequestInFlight = false
        }
        do {
            try await Self.catalogStore.synchronize(using: CompanionCatalogClient(baseURL: GatewayBaseURL.current)) { [weak self] snapshot in
                await self?.applyPublicCatalog(snapshot)
            }
        } catch CompanionCatalogError.http(404) {
            catalogRouteUnavailable = true
        } catch {
            // An unavailable or invalid manifest leaves the last good catalog
            // in place. Older backends continue to use the legacy feed.
        }
        return catalogSnapshot != nil
    }

    private func applyPublicCatalog(_ snapshot: CompanionCatalogSnapshot) {
        let firstSnapshot = catalogSnapshot == nil
        if firstSnapshot || catalogSnapshot?.activeIDs != snapshot.activeIDs {
            let previous = catalogSnapshot?.roles.map { $0.companion.catalogProfile() } ?? []
            reloadCatalogArchivedChats(known: previous + CompanionProfile.officialDiscover + publicCompanions.map(\.asProfile))
        }
        catalogSnapshot = snapshot
        discoverFeed = nil
        nextPublicCursor = nil
        publicPagingFailed = false
        if firstSnapshot {
            // An older pagination request may still be in flight.
            publicFeedRequest = UUID()
            isLoadingPublicCompanions = false
            isLoadingNextPublicPage = false
            fetchedPublicCompanions = []
            publicCompanions = []
            PublicCompanionCache.save([])
            Task { await PublicAvatarImageCache.shared.discardLegacyFiles() }
        }
    }

    func loadNextPublicPage(_ cursor: String, using service: (any CreatorCompanionService)? = nil) async {
        guard catalogSnapshot == nil, let service = service ?? container?.creatorCompanionService,
              cursor == nextPublicCursor, !isLoadingPublicCompanions, !isLoadingNextPublicPage else { return }
        let account = AccountLocalCache.accountID
        let request = publicFeedRequest
        isLoadingNextPublicPage = true
        defer {
            if publicFeedRequest == request { isLoadingNextPublicPage = false }
        }
        let isServerFeed = discoverFeed != nil
        do {
            if isServerFeed {
                let page = try await Self.withDiscoverSession {
                    try await service.discoverFeedPage(limit: PublicCompanionCache.pageSize, cursor: cursor)
                }
                guard publicFeedRequest == request, !Task.isCancelled,
                      AccountLocalCache.isStillCurrent(account),
                      var snapshot = discoverFeed else { return }
                try snapshot.append(page, after: cursor)
                applyDiscoverSnapshot(snapshot)
            } else {
                let page = try await service.rankingPage(limit: PublicCompanionCache.pageSize, cursor: cursor)
                guard publicFeedRequest == request, !Task.isCancelled,
                      AccountLocalCache.isStillCurrent(account) else { return }
                guard page.nextCursor != cursor else { throw CreatorCompanionError.invalidResponse }
                applyPublicPage(page)
            }
            publicPagingFailed = false
        } catch let CreatorCompanionError.httpError(status) where status == 410 || (isServerFeed && status == 404) {
            guard publicFeedRequest == request, !Task.isCancelled else { return }
            if status == 410, let rotation = discoverFeed?.rotation, rotation.endsAt <= .now {
                // Keep the visible page in place. The next refresh or visit
                // can start a new rotation without moving a scrolling grid.
                nextPublicCursor = nil
                return
            }
            // A refresh temporarily removes the footer and cancels its task.
            Task { @MainActor in
                guard publicFeedRequest == request else { return }
                await loadPublicCompanions(using: service)
                if nextPublicCursor == cursor { publicPagingFailed = true }
            }
        } catch {
            guard publicFeedRequest == request, !Task.isCancelled else { return }
            publicPagingFailed = true
        }
    }

    private static func withDiscoverSession<T: Sendable>(_ load: @MainActor () async throws -> T) async throws -> T {
        do {
            return try await load()
        } catch CreatorCompanionError.httpError(401) {
            guard let installationID = UUID(uuidString: PushNotificationManager.userId) else {
                throw CreatorCompanionError.httpError(401)
            }
            let result = try await BackendSession.shared.bootstrap(installationID: installationID)
            // Guest-local has no session to retry with; the public
            // catalog remains the signed-out discovery surface.
            if case .guestLocal = result { throw CreatorCompanionError.httpError(401) }
            return try await load()
        }
    }

    private func applyDiscoverSnapshot(_ snapshot: DiscoverFeedSnapshot) {
        discoverFeed = snapshot
        nextPublicCursor = snapshot.nextCursor
        let fetched = snapshot.items.compactMap { item -> PublicCompanionDTO? in
            guard !item.isOfficial, let companion = item.companion, companion.id == item.id,
                  !companion.isOfficial else { return nil }
            return companion
        }
        let merged = PublicCompanionFeed.merge(
            cached: publicCompanions, fetched: fetched, isComplete: snapshot.nextCursor == nil
        )
        publicCompanions = ReportedCompanionStore.filtered(BlockedCreatorStore.filtered(merged))
        PublicCompanionCache.save(publicCompanions)
    }

    func recordDiscoverImpressions(_ visible: Set<DiscoverAttribution>) {
        guard !visible.isEmpty, let feedID = discoverFeed?.feedID,
              let accountID = discoverFeedAccountID, accountID == BackendAuth.sessionUserID else { return }
        if impressionFeedID != feedID {
            impressionFeedID = feedID
            seenDiscoverImpressions.removeAll()
        }
        for attribution in visible where attribution.feedID == feedID {
            guard seenDiscoverImpressions.count < 512 else { break }
            if seenDiscoverImpressions.insert(attribution.companionID).inserted {
                enqueueDiscoverEvent(.impression, attribution: attribution, accountID: accountID)
            }
        }
    }

    func recordDiscoverOpen(_ attribution: DiscoverAttribution) {
        guard attribution.feedID == discoverFeed?.feedID,
              let accountID = discoverFeedAccountID, accountID == BackendAuth.sessionUserID else { return }
        let now = Date()
        var history = DiscoverChatAttributionHistory.load(accountID: accountID, now: now)
        if history.entries[attribution.profileID]?.card != attribution {
            history.entries[attribution.profileID] = DiscoverChatAttribution(card: attribution, openedAt: now)
            history.save()
        }
        enqueueDiscoverEvent(.open, attribution: attribution, accountID: accountID)
    }

    func recordDiscoverChatStart(profileID: String, attribution: DiscoverAttribution?) {
        guard let accountID = BackendAuth.sessionUserID else { return }
        let now = Date()
        let utcDay = Int(floor(now.timeIntervalSince1970 / 86_400))
        let history = DiscoverChatAttributionHistory.load(accountID: accountID, now: now)
        guard let entry = history.entries[profileID], attribution == nil || attribution == entry.card,
              entry.lastReportedUTCDay != utcDay else { return }
        let matchesDay: (DiscoverEventDelivery) -> Bool = {
            $0.utcDay == utcDay && $0.accountID == accountID && $0.attribution == entry.card
        }
        guard !pendingDiscoverEvents.contains(where: matchesDay),
              !discoverEventsInFlight.contains(where: matchesDay) else { return }
        enqueueDiscoverEvent(.chatStart, attribution: entry.card, accountID: accountID, utcDay: utcDay)
    }

    private func enqueueDiscoverEvent(
        _ type: DiscoverFeedEvent.Kind, attribution: DiscoverAttribution, accountID: String, utcDay: Int? = nil
    ) {
        guard let service = container?.creatorCompanionService else { return }
        if pendingDiscoverEvents.count >= 96 {
            guard type != .impression else { return }
            let oldestImpression = pendingDiscoverEvents.firstIndex { $0.type == .impression }
            pendingDiscoverEvents.remove(at: oldestImpression ?? 0)
        }
        pendingDiscoverEvents.append(DiscoverEventDelivery(
            accountID: accountID, attribution: attribution, type: type, utcDay: utcDay
        ))
        guard discoverEventTask == nil else { return }
        discoverEventTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            await self?.flushDiscoverEvents(using: service)
        }
    }

    private func flushDiscoverEvents(using service: any CreatorCompanionService) async {
        defer {
            discoverEventsInFlight.removeAll()
            discoverEventTask = nil
        }
        while let first = pendingDiscoverEvents.first {
            let feedID = first.attribution.feedID
            discoverEventsInFlight = Array(pendingDiscoverEvents.prefix(24).prefix {
                $0.attribution.feedID == feedID && $0.accountID == first.accountID
            })
            pendingDiscoverEvents.removeFirst(discoverEventsInFlight.count)
            guard first.accountID == BackendAuth.sessionUserID else { continue }
            let events = discoverEventsInFlight.map {
                DiscoverFeedEvent(companionID: $0.attribution.companionID, type: $0.type)
            }
            do {
                try await service.recordDiscoverEvents(feedID: feedID, events: events)
            } catch {
                // A later successful message can retry its chat start on the same day.
                continue
            }
            guard first.accountID == BackendAuth.sessionUserID else { continue }
            markDiscoverChatDaysDelivered(for: first.accountID)
        }
    }

    private func markDiscoverChatDaysDelivered(for accountID: String) {
        let delivered = discoverEventsInFlight.filter { $0.utcDay != nil }
        guard !delivered.isEmpty else { return }
        var history = DiscoverChatAttributionHistory.load(accountID: accountID, now: .now)
        for event in delivered {
            let profileID = event.attribution.profileID
            guard let day = event.utcDay, var entry = history.entries[profileID],
                  entry.card == event.attribution, (entry.lastReportedUTCDay ?? Int.min) < day else { continue }
            entry.lastReportedUTCDay = day
            history.entries[profileID] = entry
        }
        history.save()
    }

    private func applyPublicPage(_ page: PublicCompanionPage) {
        fetchedPublicCompanions.append(contentsOf: page.companions)
        nextPublicCursor = page.nextCursor
        let isComplete = page.nextCursor == nil
        let merged = PublicCompanionFeed.merge(
            cached: publicCompanions, fetched: isComplete ? fetchedPublicCompanions : page.companions,
            isComplete: isComplete
        )
        publicCompanions = ReportedCompanionStore.filtered(BlockedCreatorStore.filtered(merged))
        PublicCompanionCache.save(publicCompanions)
    }

    func submitForPublication(_ companion: CompanionProfile, acceptance: PublicationAcceptance) async {
        guard acceptance.isCurrent, let container else { return }
        // Publishing is an account action; signed out the creation
        // stays local until sign-in.
        guard let account = AccountLocalCache.accountID else {
            presentSignInPrompt()
            return
        }
        publicationReviewErrors[companion.id] = nil
        // asset:// and local:// only resolve on THIS device — publishing one
        // gives every other device an avatar link that can never load (owner
        // bug 2026-07-24: Morgana's photo never downloaded). Compiled
        // official characters ship no other way, so they simply cannot be
        // submitted to the community pool.
        guard companion.publicAvatarReference.hasPrefix("http") || companion.publicAvatarReference.hasPrefix("data:") else {
            statusMessage = String(localized: "This character needs a cloud photo before it can go public.")
            return
        }
        do {
            let result = try await container.creatorCompanionService.submit(CompanionSubmitRequest(
                name: companion.displayName,
                age: companion.age,
                subtitle: companion.subtitle,
                tags: companion.personalityTags,
                relationshipStyle: companion.relationshipStyle,
                promptProfile: companion.systemPromptProfile,
                avatarURL: companion.publicAvatarReference,
                roomScene: companion.roomScene,
                voiceId: companion.voiceId,
                creatorDisplayName: "Velora Creator",
                sourceId: companion.id,
                userId: account,
                licenseAcceptedAt: acceptance.date
            ))
            guard AccountLocalCache.isStillCurrent(account) else { return }
            statusMessage = result.status == "published"
                ? "Published to Creator Market."
                : "Submitted for review."
            // The local record must mirror what the server decided —
            // previously nothing was updated, so a submitted character kept
            // showing as plain private with a live Submit button forever.
            updateStoredPublishState(
                companion,
                to: result.status == "published"
                    ? .published(creatorDisplayName: "You", publicSlug: result.id, publishedAt: Date())
                    : .pendingReview(submittedAt: Date())
            )
            await loadPublicCompanions()
            // The open detail screen holds a value-type copy of `companion`
            // that never updates on its own — without this, the visibility
            // switch's next tap compares against the stale pre-publish state
            // and silently no-ops (owner bug 2026-07-24: "public did nothing
            // after going private").
            NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
        } catch CreatorCompanionError.reviewTextTooLarge {
            if AccountLocalCache.isStillCurrent(account) {
                publicationReviewErrors[companion.id] = String(localized: "Shorten the character details before submitting for public review.")
            }
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Submit failed: \(error.localizedDescription)")
            }
        }
    }

    /// Creator-side delist: character leaves the public pool (server record
    /// survives as hidden — owner policy) and flips to private locally.
    func unpublishCompanion(_ companion: CompanionProfile) async {
        guard let container else { return }
        let account = AccountLocalCache.accountID
        publicationReviewErrors[companion.id] = nil
        // Signed out there is no server record to delist; the local
        // flip below is the whole action.
        if let account {
        do {
            try await container.creatorCompanionService.unpublish(CompanionUnpublishRequest(
                sourceId: companion.id,
                userId: account,
                visibility: "private"
            ))
            guard AccountLocalCache.isStillCurrent(account) else { return }
            if case let .published(_, publicID, _) = companion.publishState {
                discoverFeed?.remove(companionID: publicID)
                publicCompanions.removeAll { $0.id == publicID }
                PublicCompanionCache.save(publicCompanions)
            }
        } catch {
            // A record the server never had (legacy local-only "published"
            // state) should still be flippable to private locally.
            print("[Creator] unpublish server call failed: \(error)")
        }
        }
        guard AccountLocalCache.isStillCurrent(account) else { return }
        updateStoredPublishState(companion, to: .privateOnly)
        statusMessage = String(localized: "Now private — removed from the public pool.")
        await loadPublicCompanions()
        // See matching note in submitForPublication — without this the next
        // tap back to "public" silently no-ops.
        NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
    }

    /// The shipped app never carries platform-admin credentials: the server
    /// authorizes the moderation call against the owner Apple-ID allowlist,
    /// using the app's normal session.
    @discardableResult
    func takeDownPublicCompanion(_ companion: CompanionProfile) async -> Bool {
        // Official profiles are bundled with the app. Hide the card on this device.
        if companion.isOfficial && !companion.isUserCreated {
            OfficialOverrideStore.hide(companion.id)
            statusMessage = String(localized: "Removed from your app.")
            NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
            return true
        }
        // Someone else's market character (id "pub-<record>"): platform-wide
        // takedown through the moderation endpoint. Requires the signed-in
        // Apple ID to be on the server's owner allowlist.
        if companion.id.hasPrefix("pub-") {
            guard let container else { return false }
            let account = AccountLocalCache.accountID
            do {
                let publicID = String(companion.id.dropFirst("pub-".count))
                try await container.creatorCompanionService.moderate(
                    companionId: publicID,
                    status: "hidden",
                    reason: "owner takedown"
                )
                guard AccountLocalCache.isStillCurrent(account) else { return true }
                statusMessage = String(localized: "Taken down platform-wide.")
                discoverFeed?.remove(companionID: publicID)
                publicCompanions.removeAll { $0.id == publicID }
                PublicCompanionCache.save(publicCompanions)
                await loadPublicCompanions()
                return true
            } catch {
                if AccountLocalCache.isStillCurrent(account) {
                    statusMessage = String(localized: "Take down failed: \(userFacingErrorMessage(error))")
                }
                return false
            }
        }
        guard companion.isUserCreated else { return false }
        await unpublishCompanion(companion)
        return true
    }

    private func updateStoredPublishState(_ companion: CompanionProfile, to state: CompanionPublishState) {
        let updated = companion.withPublishState(state)
        let store = AccountLocalCache.profileStore()
        var stored = (try? store.loadUserCreatedProfiles()) ?? []
        if let index = stored.firstIndex(where: { $0.id == companion.id }) {
            stored[index] = updated
            try? store.saveUserCreatedProfiles(stored)
        } else {
            // Not in the user-created store — an official seed the owner is
            // managing. Persist as a device override so the roster reflects
            // the new visibility (owner-only path; officials are compiled in).
            OfficialOverrideStore.saveOverride(updated)
        }
        NotificationCenter.default.post(name: .didRestoreCompanions, object: nil)
    }

    func reportPublicCompanion(_ companion: PublicCompanionDTO, reason: String = "unsafe content") async {
        guard let container else { return }
        let account = AccountLocalCache.accountID
        // Hide the card right away on this device; the server report
        // below still goes out for moderation. Even if the request
        // fails, the user has said they don't want to see this card.
        ReportedCompanionStore.report(companion.id)
        catalogFilterRevision += 1
        publicCompanions.removeAll { $0.id == companion.id }
        discoverFeed?.remove(companionID: companion.id)
        PublicCompanionCache.save(publicCompanions)
        guard account != nil else {
            statusMessage = String(localized: "Report submitted.")
            return
        }
        do {
            try await container.creatorCompanionService.report(CompanionReportRequest(
                companionId: companion.id,
                reason: reason
            ))
            guard AccountLocalCache.isStillCurrent(account) else { return }
            statusMessage = String(localized: "Report submitted.")
            await loadPublicCompanions()
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Report failed: \(error.localizedDescription)")
            }
        }
    }

    func blockPublicCreator(_ companion: PublicCompanionDTO) async {
        guard let container else { return }
        let account = AccountLocalCache.accountID
        // Signed out the block is device-local only.
        guard account != nil else {
            BlockedCreatorStore.block(companion.creatorId)
            catalogFilterRevision += 1
            publicCompanions = BlockedCreatorStore.filtered(publicCompanions)
            PublicCompanionCache.save(publicCompanions)
            statusMessage = String(localized: "Creator blocked.")
            return
        }
        do {
            try await container.creatorCompanionService.blockCreator(
                creatorId: companion.creatorId,
                blocked: true
            )
            // The local blocklist is per account: A's late block must not
            // land in B's namespace.
            guard AccountLocalCache.isStillCurrent(account) else { return }
            // The public pool listing is anonymous, so the server cannot apply
            // a personal blocklist there — remember it locally and filter the
            // pool on this device (the server record still backs moderation).
            BlockedCreatorStore.block(companion.creatorId)
            catalogFilterRevision += 1
            publicCompanions = BlockedCreatorStore.filtered(publicCompanions)
            PublicCompanionCache.save(publicCompanions)
            statusMessage = String(localized: "Creator blocked.")
            await loadPublicCompanions()
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Block failed: \(error.localizedDescription)")
            }
        }
    }

    func consumeCoinsIfNeeded(cost: Int) async -> Bool {
        guard requireSignedInForEnergy() else { return false }
        guard let container else { return false }
        let startAccount = AccountLocalCache.accountID
        await refresh()
        guard AccountLocalCache.isStillCurrent(startAccount) else { return false }
        guard coinBalance >= cost else {
            presentOutOfEnergyAlert()
            return false
        }
        if let billing = container.billingService {
            do {
                let account = try await billing.debit(
                    amount: cost,
                    reason: "gift",
                    referenceID: UUID().uuidString
                )
                if AccountLocalCache.isStillCurrent(startAccount) {
                    coinBalance = account.energyBalance
                    VeloraAnalytics.energySpent(action: "gift", cost: cost)
                }
                return true
            } catch {
                if AccountLocalCache.isStillCurrent(startAccount) {
                    statusMessage = String(localized: "Payment failed: \(error.localizedDescription)")
                }
                return false
            }
        }
        let consumed = await container.iapService.consumePack(bucket: IAPProductCatalog.coinBucket, count: cost)
        await refresh()
        return consumed
    }

    private func confirmServerCharge(cost: Int) async -> Bool {
        guard requireSignedInForEnergy() else { return false }
        await refresh()
        guard coinBalance >= cost else {
            presentOutOfEnergyAlert()
            return false
        }
        return true
    }

    func streamReply(
        companion: CompanionProfile,
        messages: [FigmaChatMessage],
        userText: String,
        imageData: Data? = nil,
        sceneInstruction: String? = nil,
        requireDone: Bool = false,
        onDelta: @MainActor @escaping (String) -> Void
    ) async -> Bool {
        guard let container else { return false }
        let account = AccountLocalCache.accountID
        let memoryNamespace = AccountLocalCache.memoryNamespace(for: companion)
        let startingRevision = memoryNamespace.flatMap { CompanionMemorySync.shared.revision($0) }
        let text = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || imageData != nil else { return false }

        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        if container.billingService == nil, case .requiresUpgrade = policy.chatDecision(dailyMessagesUsed: dailyChatCount()) {
            statusMessage = String(localized: "Free daily chat limit reached.")
            upgradePromptCount += 1
            return false
        }

        isStreaming = true
        defer { isStreaming = false }
        let countsTowardLimit = tier == .free
        reportUsageOnce(companion: companion)

        var assistantReply = ""
        let history = promptHistory(messages, for: companion)
        let currentMessage = ChatMessageDTO(
            role: .user,
            content: text,
            imageBase64: imageData?.base64EncodedString()
        )
        let request = ChatStreamRequest(
            conversationId: stableConversationId(for: companion),
            messages: history + [currentMessage],
            modelTierLabel: tier == .pro ? .smart : .fast,
            companionContext: CompanionContext(companion: companion),
            memories: recentMemories(for: companion, query: text),
            sceneInstruction: sceneInstruction
        )

        do {
            for try await event in container.llmService.chatStream(request) {
                switch event {
                case .delta(let text):
                    guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return false }
                    if countsTowardLimit && assistantReply.isEmpty && !text.isEmpty { incrementDailyChatCount() }
                    assistantReply += text
                    onDelta(text)
                case .moderationBlock(let message):
                    if AccountLocalCache.isStillCurrent(account) { statusMessage = message }
                    return false
                case .memoryUpdate, .moodUpdate, .toolUse:
                    continue
                case .done:
                    if AccountLocalCache.isStillCurrent(account) {
                        extractMemories(userMessage: text, companionResponse: assistantReply, companion: companion, namespace: memoryNamespace, account: account, startingRevision: startingRevision)
                        await refresh()
                    }
                    return true
                }
            }
            // A call caption can be visible before an interrupted stream ends.
            guard !requireDone, !Task.isCancelled, !assistantReply.isEmpty else { return false }
            if AccountLocalCache.isStillCurrent(account) {
                await refresh()
                extractMemories(userMessage: text, companionResponse: assistantReply, companion: companion, namespace: memoryNamespace, account: account, startingRevision: startingRevision)
            }
            return true
        } catch is CancellationError {
            if AccountLocalCache.isStillCurrent(account) { statusMessage = nil }
            return false
        } catch BackendSessionError.freeChatResets(let reset) {
            if AccountLocalCache.isStillCurrent(account) {
                chatLimitNotice = (AccountLocalCache.localNamespaceID, reset)
                statusMessage = String(localized: "Free daily chat limit reached.")
                upgradePromptCount += 1
            }
            return false
        } catch BackendSessionError.freeChatLimitReached {
            // Backend allowance (app_transaction_id counter) exhausted:
            // prompt sign-in/subscribe, never fail silently.
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Free daily chat limit reached.")
                upgradePromptCount += 1
            }
            return false
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Reply failed: \(userFacingErrorMessage(error))")
            }
            return false
        }
    }

    /// Auto-greeting for Call/Live: the companion speaks first, no user text needed.
    /// Injects a hidden system instruction rather than a real user message.
    func streamOpening(
        companion: CompanionProfile,
        messages: [FigmaChatMessage],
        onDelta: @MainActor @escaping (String) -> Void
    ) async -> Bool {
        guard let container else { return false }
        let account = AccountLocalCache.accountID

        // Never judge the allowance on a tier that hasn't loaded yet: opening a
        // call in the first moments after launch read .free and refused the
        // greeting outright.
        if !hasLoadedEntitlements { await refresh() }

        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        if container.billingService == nil, case .requiresUpgrade = policy.chatDecision(dailyMessagesUsed: dailyChatCount()) {
            // Status text only, no paywall: this greeting fires by itself when
            // the Live/Call screen opens. Presenting the paywall here made it
            // unclosable — dismissing returned to the screen, which greeted
            // again and re-presented it (owner report 2026-07-25). The paywall
            // belongs to actions the user actually took.
            statusMessage = String(localized: "Free daily chat limit reached.")
            return false
        }

        isStreaming = true
        defer { isStreaming = false }
        let countsTowardLimit = tier == .free

        // The companion speaks first here — there's no user text yet to read
        // a language off of, so without this hint the opening line always
        // defaults to English regardless of the device's language (owner
        // report 2026-07-24). Once the user actually writes/speaks, the
        // system prompt's "reply in whatever language the user writes in"
        // rule takes over and this hint no longer matters.
        let deviceLanguageCode = Locale.preferredLanguages.first ?? "en"
        let deviceLanguageName = Locale.current.localizedString(forIdentifier: deviceLanguageCode) ?? deviceLanguageCode
        let instruction = """
        The user just opened a live voice/video session with you and hasn't said anything yet. \
        Speak up first — one short, natural line. If there is prior conversation history, pick \
        the thread back up: casually reference a specific detail, question, or unfinished moment \
        from your recent chats, as if you'd been thinking about it since. Only when there is no \
        history at all, open with a warm, curious first-meeting line instead. \
        Don't literally say "hello" or "welcome". Keep it brief. \
        The user's device is set to \(deviceLanguageName) — since they haven't written anything \
        yet, open in that language (unless the conversation history clearly shows they actually \
        write in a different one, in which case match the history instead).
        """

        var assistantReply = ""
        let history = promptHistory(messages, for: companion)
        // sceneInstruction rides as its own field, merged server-side into
        // the one system message the Gateway allows — NOT appended to
        // `messages` as a second role:"system" entry, which the Gateway's
        // anti-prompt-injection guard rejects outright (owner report
        // 2026-07-24: every Call/Live auto-greeting 422'd because of this).
        let request = ChatStreamRequest(
            conversationId: stableConversationId(for: companion),
            messages: history,
            modelTierLabel: tier == .pro ? .smart : .fast,
            companionContext: CompanionContext(companion: companion),
            memories: recentMemories(for: companion),
            sceneInstruction: instruction
        )

        do {
            for try await event in container.llmService.chatStream(request) {
                switch event {
                case .delta(let text):
                    guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return false }
                    if countsTowardLimit && assistantReply.isEmpty && !text.isEmpty { incrementDailyChatCount() }
                    assistantReply += text
                    onDelta(text)
                case .moderationBlock(let message):
                    if AccountLocalCache.isStillCurrent(account) { statusMessage = message }
                    return false
                case .memoryUpdate, .moodUpdate, .toolUse:
                    continue
                case .done:
                    await refresh()
                    return true
                }
            }
            return false // No .done, so the caption may still be partial.
        } catch is CancellationError {
            if AccountLocalCache.isStillCurrent(account) { statusMessage = nil }
            return false
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Reply failed: \(userFacingErrorMessage(error))")
            }
            return false
        }
    }

    /// In-character reaction to a live gift. Deliberately NOT gated on the
    /// daily chat allowance: the user just spent Energy on the gift, so the
    /// emotional payoff must never be swallowed by a paywall.
    func streamGiftReaction(
        companion: CompanionProfile,
        messages: [FigmaChatMessage],
        giftName: String,
        giftCost: Int,
        onDelta: @MainActor @escaping (String) -> Void
    ) async -> Bool {
        guard let container else { return false }
        let account = AccountLocalCache.accountID

        isStreaming = true
        defer { isStreaming = false }

        let instruction = """
        The user just sent you a gift in the live room: a \(giftName). \
        React out loud, in character, right now — delighted, personal, maybe teasing, \
        like they just handed it to you on camera. One or two short sentences. \
        The gift's relative value is \(giftCost) on a 5-120 scale: the more precious it is, \
        the bigger and warmer your reaction should be. \
        Never mention Energy, coins, prices, or money — react to the gift itself.
        """

        var assistantReply = ""
        let history = promptHistory(messages, for: companion)
        // Same fix as streamOpening: sceneInstruction merges into the single
        // system message server-side instead of riding as a second
        // role:"system" entry, which the Gateway rejects outright.
        let request = ChatStreamRequest(
            conversationId: stableConversationId(for: companion),
            messages: history,
            modelTierLabel: tier == .pro ? .smart : .fast,
            companionContext: CompanionContext(companion: companion),
            memories: recentMemories(for: companion),
            sceneInstruction: instruction
        )

        do {
            for try await event in container.llmService.chatStream(request) {
                switch event {
                case .delta(let text):
                    assistantReply += text
                    onDelta(text)
                case .moderationBlock(let message):
                    if AccountLocalCache.isStillCurrent(account) { statusMessage = message }
                    return false
                case .memoryUpdate, .moodUpdate, .toolUse:
                    continue
                case .done:
                    return true
                }
            }
            return false // No .done, so the caption may still be partial.
        } catch is CancellationError {
            if AccountLocalCache.isStillCurrent(account) { statusMessage = nil }
            return false
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                statusMessage = String(localized: "Reply failed: \(userFacingErrorMessage(error))")
            }
            return false
        }
    }

    /// Immediately halt in-progress TTS playback (used for barge-in interruption).
    ///
    /// Stopping the player only silences audio that is already playing. Fish
    func stopSpeaking() {
        container?.ttsService.stop()
    }

    /// `userInitiated` gates the paywall, not the entitlement check: an
    /// auto-greeting that can't be voiced leaves a status line, while a reply
    /// the user asked for presents the upgrade screen.
    @discardableResult
    func speak(_ text: String, companion: CompanionProfile, userInitiated: Bool = true, spaceAutoplay: Bool = false) async -> Bool {
        guard let audio = await synthesizeVoice(text, companion: companion, userInitiated: userInitiated, quiet: false) else {
            return false
        }
        guard !Task.isCancelled else { return false }
        return await playVoice(audio, lipSync: !spaceAutoplay)
    }

    /// Fixed story lines are served from audio prepared ahead of time.
    /// A miss stays quiet here; playback reports that the line has no voice.
    func preparedSpaceVoice(_ text: String, companion: CompanionProfile) async -> Data? {
        guard container != nil, let role = companion.flagship?.rawValue else { return nil }
        return await StorySpaceVoice.fetch(role: role, text: text)
    }

    @discardableResult
    func playSpaceVoice(_ data: Data) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await playVoice(data, lipSync: false)
    }

    private func synthesizeVoice(_ text: String, companion: CompanionProfile, userInitiated: Bool, quiet: Bool) async -> Data? {
        guard requireSignedInForEnergy(prompt: userInitiated) else { return nil }
        guard let container else { return nil }
        let account = AccountLocalCache.accountID
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        // Story-space replies auto-voice after a choice (owner decision
        // 2026-12-25), but autoplay must not bypass the Energy check: with
        // an empty wallet the backend rejected synthesis and the reply
        // silently never played, with no top-up prompt (owner report
        // 2026-12-25). The normal decision applies — allowance first, then
        // Energy, and an empty wallet raises the out-of-Energy alert.
        switch policy.ttsDecision(messagesUsedThisMonth: monthlyTTSMessagesUsed()) {
        case .allowed:
            break
        case .requiresCoins(let cost):
            if quiet {
                guard coinBalance >= cost else { return nil }
            } else {
                guard await confirmServerCharge(cost: cost) else { return nil }
            }
        case .requiresUpgrade:
            if !quiet {
                statusMessage = String(localized: "Voice requires Pro.")
                if userInitiated { upgradePromptCount += 1 }
            }
            return nil
        }

        guard AccountLocalCache.isStillCurrent(account) else { return nil }
        do {
            container.ttsService.setVoice(companion.voiceId)
            let audio = try await container.ttsService.synthesize(text: text)
            incrementMonthlyTTSMessages(expectedAccount: .some(account))
            await refresh()
            return audio
        } catch {
            if !quiet, AccountLocalCache.isStillCurrent(account) {
                if isInsufficientEnergyError(error) {
                    presentOutOfEnergyAlert()
                } else {
                    statusMessage = String(localized: "TTS failed: \(error.localizedDescription)")
                }
            }
            return nil
        }
    }

    private func playVoice(_ data: Data, lipSync: Bool = true) async -> Bool {
        guard let container else { return false }
        do {
            try await container.ttsService.playAudio(data: data, lipSync: lipSync)
            return true
        } catch {
            statusMessage = String(localized: "TTS failed: \(error.localizedDescription)")
            return false
        }
    }

    func previewVoice(_ voiceType: String, text: String) async {
        guard requireSignedInForEnergy() else { return }
        guard let container else { return }
        let account = AccountLocalCache.accountID
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        // Story-space replies always voice (owner decision 2026-12-25): the
        // entitlement gate silently swallowed them for non-Pro accounts.
        switch policy.ttsDecision(messagesUsedThisMonth: monthlyTTSMessagesUsed()) {
        case .allowed:
            break
        case .requiresCoins(let cost):
            guard await confirmServerCharge(cost: cost) else { return }
        case .requiresUpgrade:
            statusMessage = String(localized: "Voice requires Pro.")
            upgradePromptCount += 1
            return
        }

        // Pre-send account check (see generateCompanionImage).
        guard AccountLocalCache.isStillCurrent(account) else { return }
        do {
            container.ttsService.setVoice(voiceType)
            try await container.ttsService.speak(text: text)
            incrementMonthlyTTSMessages(expectedAccount: .some(account))
            await refresh()
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                if isInsufficientEnergyError(error) {
                    presentOutOfEnergyAlert()
                } else {
                    statusMessage = String(localized: "TTS failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private(set) var historyRevision = 0

    func loadChatMessages(for companion: CompanionProfile, includesGreeting: Bool = true) -> [FigmaChatMessage] {
        let cached = cachedChatMessages(for: companion)
        return ProactiveInbox.shared.merge(cached.isEmpty && includesGreeting ? FigmaChatMessage.seed(for: companion) : cached, for: companion.id)
    }

    func deliverStoryClosing(_ text: String, event: String, companion: CompanionProfile, account: String) throws {
        guard AccountLocalCache.isStillCurrent(account) else { throw CocoaError(.userCancelled) }
        var thread = loadChatMessages(for: companion, includesGreeting: false)
        guard !thread.contains(where: { $0.spaceClosingID == event }) else { return }
        let id = max(FigmaChatMessage.nextId(), (thread.last?.id ?? 0) + 1)
        thread.append(FigmaChatMessage(id: id, fromUser: false, kind: .text(text),
                                       time: FigmaChatMessage.currentTimeString(), spaceClosingID: event))
        saveChatMessages(thread, for: companion, expectedAccount: .some(account))
        guard AccountLocalCache.isStillCurrent(account),
              cachedChatMessages(for: companion).last?.spaceClosingID == event else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Stream captions in memory only. A single completed assistant message
    /// enters the outbox, with the sync ID created before the first delta.
    func updateCallReply(
        _ messages: inout [FigmaChatMessage], id: Int, text: String,
        companion: CompanionProfile, account: String?, completed: Bool = false
    ) {
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account),
              let index = messages.lastIndex(where: { $0.id == id && !$0.fromUser }),
              messages[index].syncIncomplete == true else { return }
        messages[index].kind = .text(text)
        guard completed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        messages[index].syncIncomplete = false
        saveChatMessages(messages.filter { $0.syncIncomplete != true }, for: companion, expectedAccount: .some(account))
    }

    /// `expectedAccount` binds an async write-back to the account that
    /// started it (outer nil = synchronous caller, current namespace is
    /// correct by construction). A stale account's thread must never be
    /// saved into the next account's chat-history namespace.
    func saveChatMessages(
        _ messages: [FigmaChatMessage],
        for companion: CompanionProfile,
        expectedAccount: String?? = nil
    ) {
        if let expectedAccount, !AccountLocalCache.isStillCurrent(expectedAccount) { return }
        let trimmed = Array(messages.filter { $0.isProactiveInboxMessage != true }.suffix(80))
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        AccountLocalCache.set(data, forLegacyKey: chatHistoryKey(for: companion))
        if let account = AccountLocalCache.accountID, trimmed.last?.syncIncomplete != true {
            ChatUploadQueue.shared.stage(trimmed, companion: companion.id, account: account)
        }
        if companion.id != CompanionProfile.liveHost.id { historyRevision &+= 1 }
        if trimmed.contains(where: \.fromUser) {
            var names = AccountLocalCache.dictionary(forLegacyKey: Self.catalogChatNamesKey) as? [String: String] ?? [:]
            if names[companion.id] != companion.displayName {
                names[companion.id] = companion.displayName
                AccountLocalCache.set(names, forLegacyKey: Self.catalogChatNamesKey)
            }
        }
    }

    private static let catalogChatNamesKey = "velora.catalogChatNames"

    func reloadCatalogArchivedChats(known: [CompanionProfile] = []) {
        let legacyPrefix = "velora.chatHistory."
        guard let accountPrefix = AccountLocalCache.scopedKey(forLegacyKey: legacyPrefix) else {
            catalogArchivedChats = []
            return
        }
        var names = AccountLocalCache.dictionary(forLegacyKey: Self.catalogChatNamesKey) as? [String: String] ?? [:]
        let previousNames = names
        let knownNames = Dictionary(known.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        let canReadLegacy = AccountLocalCache.ownsLegacyData
        let existing = UserDefaults.standard.dictionaryRepresentation().keys.compactMap { key -> String? in
            if key.hasPrefix(accountPrefix) { return String(key.dropFirst(accountPrefix.count)) }
            if canReadLegacy && key.hasPrefix(legacyPrefix) { return String(key.dropFirst(legacyPrefix.count)) }
            return nil
        }
        catalogArchivedChats = Set(existing).sorted().map { id in
            if let knownName = knownNames[id] { names[id] = knownName }
            return CompanionProfile(
                id: id, displayName: names[id] ?? String(localized: "Unavailable companion"), age: 0,
                subtitle: "", relationshipStyle: "", personalityTags: [], hobbies: [],
                systemPromptProfile: "", imageName: "avatar_placeholder", roomScene: "", voiceId: "",
                isOfficial: false, isUserCreated: false, isPremium: false
            )
        }
        if names != previousNames { AccountLocalCache.set(names, forLegacyKey: Self.catalogChatNamesKey) }
    }

    /// Erase one conversation (owner request 2026-07-17: swipe/long-press
    /// delete in Chats). Owner 2026-12-21: deletion also clears the
    /// server-side relationship (usage, memories, tombstone) so web and
    /// phone agree; re-chatting revives it server-side.
    /// Server first, local second (owner report 2026-12-21): the dialog
    /// promises memories are cleared on every device, so a failed server
    /// delete must keep the local conversation and ask for a retry
    /// instead of silently pretending it worked.
    func deleteConversation(for companion: CompanionProfile) async {
        // Signed out the conversation exists only on this device, so
        // local deletion is the whole deletion.
        if let service = container?.creatorCompanionService,
           let account = BackendAuth.sessionUserID {
            do {
                try await service.deleteChattedCompanion(companionId: companion.id)
            } catch {
                if account == BackendAuth.sessionUserID {
                    statusMessage = String(localized: "Couldn't delete this conversation. Check your connection and try again.")
                }
                return
            }
            // Account switched while the request was in flight: the server
            // delete belonged to the old account; never clear the new
            // account's local data.
            guard account == BackendAuth.sessionUserID else { return }
        }
        if let modelContext, let scope = AccountLocalCache.memoryNamespace(for: companion) {
            do {
                let items = try modelContext.fetch(StoredMemoryItem.recentDescriptor(namespace: scope))
                try CompanionMemorySync.shared.stage(items, for: companion.id, deleting: true)
            } catch {
                statusMessage = String(localized: "Couldn't save changes on this device.")
                return
            }
        }
        ChatUploadQueue.shared.discard(companion: companion.id)
        AccountLocalCache.remove(legacyKey: chatHistoryKey(for: companion))
        historyRevision &+= 1
        var names = AccountLocalCache.dictionary(forLegacyKey: Self.catalogChatNamesKey) as? [String: String] ?? [:]
        names.removeValue(forKey: companion.id)
        AccountLocalCache.set(names, forLegacyKey: Self.catalogChatNamesKey)
        catalogArchivedChats.removeAll { $0.id == companion.id }
        ProactiveInbox.shared.deleteMessages(for: companion.id)
    }


    /// Web-delete -> phone sync (owner request 2026-12-21): the adopted
    /// endpoint returns server tombstones for conversations deleted on
    /// another device. Apply them to local state so Chats agrees with
    /// web. Guards: only the signed-in account that started the fetch,
    /// and any failure (offline, server error) deletes nothing locally.
    /// Re-chatting clears the tombstone server-side, so a character the
    /// user revived never appears in the deleted list.
    func syncAdoptedDeletions() async {
        guard let account = BackendAuth.sessionUserID,
              let service = container?.creatorCompanionService else { return }
        let adopted: AdoptedCompanions
        do {
            adopted = try await service.adoptedCompanions(userId: account)
        } catch {
            return
        }
        guard account == BackendAuth.sessionUserID,
              !adopted.deletedCompanionIDs.isEmpty else { return }
        var variants = Set<String>()
        for id in adopted.deletedCompanionIDs {
            variants.formUnion(Self.companionIDVariants(id))
        }
        guard !variants.isEmpty else { return }
        // Local memories: stage deletion so sync cannot resurrect them.
        if let modelContext {
            for id in variants {
                guard let scope = AccountLocalCache.memoryNamespace(companionID: id),
                      let items = try? modelContext.fetch(StoredMemoryItem.recentDescriptor(namespace: scope)),
                      !items.isEmpty else { continue }
                try? CompanionMemorySync.shared.stage(items, for: id, deleting: true)
            }
        }
        for id in variants {
            ChatUploadQueue.shared.discard(companion: id)
            AccountLocalCache.remove(legacyKey: "velora.chatHistory.\(id)")
            ProactiveInbox.shared.deleteMessages(for: id)
        }
        var names = AccountLocalCache.dictionary(forLegacyKey: Self.catalogChatNamesKey) as? [String: String] ?? [:]
        let previousNames = names
        for id in variants { names.removeValue(forKey: id) }
        if names != previousNames {
            AccountLocalCache.set(names, forLegacyKey: Self.catalogChatNamesKey)
        }
        catalogArchivedChats.removeAll { variants.contains($0.id) }
        historyRevision &+= 1
    }

    private static func companionIDVariants(_ rawID: String) -> [String] {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return [] }
        var bare = id
        if bare.hasPrefix("pub-") { bare = String(bare.dropFirst(4)) }
        if bare.hasPrefix("official-") { bare = String(bare.dropFirst(9)) }
        return Array(Set([id, bare, "pub-\(bare)", "official-\(bare)"]))
    }

    private func cachedChatMessages(for companion: CompanionProfile) -> [FigmaChatMessage] {
        guard let data = AccountLocalCache.data(forLegacyKey: chatHistoryKey(for: companion)),
              let decoded = try? JSONDecoder().decode([FigmaChatMessage].self, from: data) else {
            return []
        }
        return decoded
    }

    func hasCompletedTextChat(for companion: CompanionProfile) -> Bool {
        if ProactivePreferencesStore.shared.chattedCompanions.contains(where: { $0.id == companion.id }) { return true }
        return cachedChatMessages(for: companion).contains {
            $0.fromUser && $0.didCompleteUserTurn != false && $0.isVivienneStoryEcho != true
        }
    }

    func hasTextChatHistory(for companion: CompanionProfile) -> Bool {
        if ProactivePreferencesStore.shared.chattedCompanions.contains(where: { $0.id == companion.id }) { return true }
        return cachedChatMessages(for: companion).contains { message in
            guard message.fromUser else { return false }
            switch message.kind {
            case .text(let text): return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .userImage: return true
            default: return false
            }
        }
    }

    func generateCompanionImage(for companion: CompanionProfile, quality: ImageGenerateRequest.Quality = .standard) async {
        guard requireSignedInForEnergy() else { return }
        guard let container else { return }
        let account = AccountLocalCache.accountID
        let imageTier: ImageQualityTier = quality == .hd ? .premium : .standard
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        switch policy.imageDecision(quality: imageTier, imagesUsedThisMonth: monthlyImagesTotal()) {
        case .allowed:
            break
        case .requiresCoins(let cost):
            guard await confirmServerCharge(cost: cost) else { return }
        case .requiresUpgrade:
            statusMessage = quality == .hd ? String(localized: "HD images require Pro.") : String(localized: "Image generation requires Pro.")
            upgradePromptCount += 1
            return
        }

        isGeneratingImage = true
        defer { isGeneratingImage = false }

        do {
            let reference = await avatarReference(for: companion)
            // Pre-send account check: the charge confirmation and reference
            // fetch above are awaits — if the account switched meanwhile,
            // sending now would bill the new session for the old account's
            // reference photo. Cancel instead of sending.
            guard AccountLocalCache.isStillCurrent(account) else { return }
            let identity = reference != nil
                ? "Use ONLY the facial identity, bone structure, and hair color/style from the reference image — completely ignore its lighting, color grading, mood, and environment; this is a brand-new photo. Keep the reference image's art style. Clear smooth skin, no freckles unless the character is explicitly freckled. "
                : ""
            let response = try await container.imageService.generate(ImageGenerateRequest(
                // Name omitted on purpose — see generateChatPhoto: BFL blocks
                // IP-adjacent character names outright.
                prompt: "\(identity)Beautiful attractive portrait of \(reference != nil ? "the woman in the reference image" : "a beautiful woman"). \(VeloraImageStyle.freshColor)",
                style: companion.roomScene,
                aspectRatio: .nineToSixteen,
                quality: quality,
                costAuthorization: imageCostAuthorization(for: quality),
                inputImageB64: reference?.b64,
                faceLockAuthorized: reference != nil ? true : nil,
                referenceAssetID: reference?.assetID
            ))
            // Discard the late result after an account switch: the record,
            // counter, and UI pointers belong to the starting account.
            guard AccountLocalCache.isStillCurrent(account) else { return }
            lastGeneratedImageURL = response.url
            lastGeneratedImageCompanionId = companion.id
            modelContext?.insert(ImageGenerationRecord(
                accountID: account ?? "",
                companionId: companion.id,
                prompt: "A tasteful portrait of \(companion.displayName), romantic AI companion aesthetic. \(VeloraImageStyle.freshColor)",
                style: companion.roomScene,
                aspectRatio: ImageGenerateRequest.AspectRatio.nineToSixteen.rawValue,
                quality: quality.rawValue,
                remoteURL: response.url.absoluteString
            ))
            try? modelContext?.save()
            incrementMonthlyImageCount(quality: quality, expectedAccount: .some(account))
            statusMessage = String(localized: "Image generated.")
            VeloraAnalytics.imageGenerated(companionId: companion.id, quality: quality.rawValue)
            await refresh()
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                if isInsufficientEnergyError(error) {
                    presentOutOfEnergyAlert()
                } else {
                    statusMessage = String(localized: "Image failed: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Charge one voice-allowance use for switching a companion's voice in
    /// the edit sheet (owner pricing rule 2026-07-16): free tier is blocked,
    /// the monthly allowance covers it first, then Energy at the
    /// per-playback price. Returns false when blocked or unpaid.
    /// Face lock (owner 2026-07-17): every generated photo must be the
    /// SAME person, so the companion's avatar rides along as a FLUX.2
    /// reference image. Downscaled to keep the payload small.
    /// Reference image for identity-locked generation, with provenance:
    /// `assetID` is set only when the bytes were actually loaded from the
    /// companion's own server-hosted generated avatar, so the gateway can
    /// confirm the synthetic source via `reference_asset_id`. The stable
    /// content-hash ID saved on the profile at generation/upload time
    /// wins; the `/avatars/<file>` filename derived from the URL is only
    /// a fallback for profiles saved before the ID was persisted — that
    /// filename stops resolving after a re-upload or visibility switch
    /// renames the file, which used to 403 normal generation. Bundled,
    /// local, provider-URL and fallback references carry no asset ID and
    /// keep the `face_lock_authorized: true` fallback at the call site.
    func avatarReference(for companion: CompanionProfile) async -> (b64: String, assetID: String?)? {
        var image: UIImage?
        var assetID: String?
        switch companion.avatarSource {
        case .bundledAsset(let name):
            image = UIImage(named: name)
        case .localImage(let fileName):
            let url = CompanionAvatarStore().fileURL(for: fileName)
            if let data = try? Data(contentsOf: url) { image = UIImage(data: data) }
        case .generatedImage(let urlString, _):
            if let url = URL(string: urlString) {
                if url.isFileURL, let data = try? Data(contentsOf: url) {
                    image = UIImage(data: data)
                } else if let (data, _) = try? await URLSession.shared.data(from: url) {
                    image = UIImage(data: data)
                    if image != nil {
                        let savedID = companion.avatarReferenceAssetID?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        assetID = (savedID?.isEmpty == false ? savedID : nil)
                            ?? Self.serverAvatarAssetID(from: url)
                    }
                }
            }
        }
        if image == nil {
            image = UIImage(named: companion.imageName)
            assetID = nil
        }
        guard let source = image else { return nil }

        let maxSide: CGFloat = 768
        let scale = min(1, maxSide / max(source.size.width, source.size.height))
        let targetSize = CGSize(width: source.size.width * scale, height: source.size.height * scale)
        // scale = 1 renders 768 POINTS as 768 PIXELS. The default follows the
        // screen (3x on this device), so the "768" cap silently produced a
        // 2304px render — ~850KB of JPEG, 1.13MB once base64'd, which the
        // gateway rejected with 413 (its body cap is 1MB) before any handler
        // ran, so nothing was ever logged server-side. Owner report
        // 2026-07-28: every chat photo failed with "photo wouldn't send".
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let scaled = renderer.image { _ in source.draw(in: CGRect(origin: .zero, size: targetSize)) }
        guard let b64 = scaled.jpegData(compressionQuality: 0.85)?.base64EncodedString() else { return nil }
        return (b64: b64, assetID: assetID)
    }

    /// Extracts the server asset identifier from an avatar URL, mirroring
    /// the gateway's unified avatar-asset parser: own origin only, path
    /// exactly `/avatars/<single filename segment>`, conservative charset.
    /// Anything else (provider URLs, query/fragment tricks, nested paths)
    /// yields nil and the caller falls back to the authorization flag.
    static func serverAvatarAssetID(from url: URL) -> String? {
        guard url.scheme == "https",
              let host = url.host?.lowercased(),
              host == "velora.black" || host == "www.velora.black" else { return nil }
        let components = url.pathComponents
        guard components.count == 3, components[1] == "avatars" else { return nil }
        let fileName = components[2]
        guard !fileName.isEmpty, fileName != ".", fileName != "..",
              fileName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" })
        else { return nil }
        return fileName
    }

    /// Chat-requested photo (owner 2026-07-17: "I want to see you" must
    /// deliver a photo, never "I'm just a voice"). The TEXT model distills
    /// the whole conversation into the scene description — no chat history
    /// is sent to the image API. Quality follows the tier line: Pro = HD
    /// from the 60/month pool, free = standard for Energy.
    /// `expectedAccount` binds the whole generation (charge confirmation,
    /// reference fetch, send) to the account that started the turn which
    /// requested the photo. Without it, a switch during the streamed reply
    /// would let this capture the NEW account and send the old account's
    /// reference photo under the new session.
    func generateChatPhoto(for companion: CompanionProfile, description: String, expectedAccount: String?? = nil) async -> String? {
        guard requireSignedInForEnergy() else { return nil }
        guard let container else { return nil }
        let account: String?
        if let expectedAccount { account = expectedAccount } else { account = AccountLocalCache.accountID }
        // The requesting turn may already belong to a previous account.
        guard AccountLocalCache.isStillCurrent(account) else { return nil }
        let quality: ImageGenerateRequest.Quality = tier == .pro ? .hd : .standard
        let imageTier: ImageQualityTier = quality == .hd ? .premium : .standard
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        let decision = policy.imageDecision(quality: imageTier, imagesUsedThisMonth: monthlyImagesTotal())
        switch decision {
        case .allowed:
            break
        case .requiresCoins(let cost):
            let ok = await confirmServerCharge(cost: cost)
            guard ok else { return nil }
        case .requiresUpgrade:
            statusMessage = String(localized: "Image generation requires Pro.")
            upgradePromptCount += 1
            return nil
        }

        isGeneratingImage = true
        defer { isGeneratingImage = false }

        do {
            let reference = await avatarReference(for: companion)
            let identity = reference != nil
                ? "Use ONLY the facial identity, bone structure, and hair color/style from the reference image — completely ignore its lighting, color grading, mood, and environment; this is a brand-new photo in the scene described below. Keep the reference image's art style (realistic stays realistic, anime stays anime) unless the scene description explicitly requests another style. Clear smooth skin, no freckles unless the character is explicitly freckled. "
                : ""
            let landscape = PhotoTag.isLandscape(description)
            let scene = PhotoTag.sceneDescription(description)
            // "Phone-photo framing" reads to the generator as arm's-length
            // selfie, which stacked with the old "portrait shot" rule to make
            // every single photo a head-and-shoulders crop (owner report
            // 2026-07-28). Framing now comes from the scene description, which
            // the model is told to state explicitly.
            // The companion's NAME is deliberately absent. BFL's moderation
            // blocklists well-known game/anime character names for IP reasons:
            // "Seraphine" (a League of Legends champion) was refused 100% of
            // the time — identical prompt, identical reference photo, only the
            // name swapped, and Aria/Elara/Vivienne all passed (owner report
            // 2026-07-28, verified with a controlled server-side test). The
            // name never contributed to the image anyway; likeness comes from
            // the reference photo and the scene text.
            let subject = reference != nil ? "the woman in the reference image" : "a beautiful woman"
            let prompt = "\(identity)Beautiful attractive candid photo of \(subject). Scene: \(scene). \(landscape ? "Wide landscape framing. " : "")\(VeloraImageStyle.freshColor) Natural camera distance — do not crop to a headshot unless the scene asks for a close-up. Safe for work."
            // Pre-send account check (see generateCompanionImage).
            guard AccountLocalCache.isStillCurrent(account) else { return nil }
            let response = try await container.imageService.generate(ImageGenerateRequest(
                prompt: prompt,
                style: companion.roomScene,
                aspectRatio: landscape ? .sixteenToNine : .nineToSixteen,
                quality: quality,
                costAuthorization: imageCostAuthorization(for: quality),
                inputImageB64: reference?.b64,
                faceLockAuthorized: reference != nil ? true : nil,
                referenceAssetID: reference?.assetID
            ))
            guard AccountLocalCache.isStillCurrent(account) else { return nil }
            incrementMonthlyImageCount(quality: quality, expectedAccount: .some(account))
            await refresh()
            return response.url.absoluteString
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                if isInsufficientEnergyError(error) {
                    presentOutOfEnergyAlert()
                } else {
                    statusMessage = String(localized: "Image failed: \(error.localizedDescription)")
                }
            }
            return nil
        }
    }

    /// Same, from Call/Live: the photo lands in the persisted chat thread
    /// so it's waiting when the call ends.
    func generateChatPhotoDetached(for companion: CompanionProfile, description: String) async {
        let account = AccountLocalCache.accountID
        guard let url = await generateChatPhoto(for: companion, description: description, expectedAccount: .some(account)),
              AccountLocalCache.isStillCurrent(account) else { return }
        var thread = loadChatMessages(for: companion)
        thread.append(FigmaChatMessage(
            id: FigmaChatMessage.nextId(), fromUser: false,
            kind: .photo(unlocked: true, caption: "", imageUrl: url),
            time: FigmaChatMessage.currentTimeString(),
            photoAspect: PhotoTag.isLandscape(description) ? 16.0 / 9.0 : 9.0 / 16.0
        ))
        saveChatMessages(thread, for: companion, expectedAccount: .some(account))
    }

    /// Switching voices is FREE for paid users (owner 2026-07-17: a
    /// switch plays no audio, so it must not touch the 240-reply pool).
    /// Free users still have no voice editing at all.
    func chargeVoiceSwitch() async -> Bool {
        guard requireSignedInForEnergy() else { return false }
        guard tier != .free else {
            statusMessage = String(localized: "Voice editing requires Pro.")
            upgradePromptCount += 1
            return false
        }
        return true
    }

    /// Regenerate a companion's portrait for the edit sheet. Counts against
    /// the Pro image allowance, then Energy (owner pricing rule 2026-07-16).
    /// `referenceB64` (an uploaded photo) face-locks the generation to that
    /// face; nil generates freely — owner's three rules 2026-07-18.
    /// Returns the new avatar source, or nil when blocked/failed.
    /// `expectedAccount` binds the send to the account that fetched the
    /// reference photo (edit sheet); without it a switch during that fetch
    /// would capture the new account here and send the old reference
    /// under the new session.
    func regenerateAvatar(for companion: CompanionProfile, referenceB64: String? = nil, faceLockAuthorized: Bool = false, referenceAssetID: String? = nil, expectedAccount: String?? = nil) async -> (source: CompanionAvatarSource, referenceAssetID: String?)? {
        guard requireSignedInForEnergy() else { return nil }
        guard let container else { return nil }
        let account: String?
        if let expectedAccount { account = expectedAccount } else { account = AccountLocalCache.accountID }
        guard AccountLocalCache.isStillCurrent(account) else { return nil }
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        switch policy.imageDecision(quality: .standard, imagesUsedThisMonth: monthlyImagesTotal()) {
        case .allowed:
            break
        case .requiresCoins(let cost):
            guard await confirmServerCharge(cost: cost) else { return nil }
        case .requiresUpgrade:
            statusMessage = String(localized: "Avatar regeneration requires Pro.")
            upgradePromptCount += 1
            return nil
        }

        // Reuse the prompt the current avatar was generated from so the
        // character's look stays consistent across regenerations.
        var prompt: String
        if case .generatedImage(_, let existing) = companion.avatarSource, !existing.isEmpty {
            prompt = existing
        } else {
            // Name omitted on purpose — see generateChatPhoto. Deliberately says
            // nothing about gender or art style: this branch runs for every
            // companion with no previously-generated avatar (all bundled-asset
            // officials included), and the old wording ("a beautiful woman")
            // overrode the character's actual look — regenerating a male anime
            // companion returned a photorealistic woman (owner report
            // 2026-08-07). The reference image now carries identity and style.
            prompt = "A tasteful portrait of this character, romantic AI companion aesthetic. \(VeloraImageStyle.freshColor)"
        }
        if referenceB64 != nil {
            prompt = "Use ONLY the facial identity, bone structure, and hair color/style from the reference image — this is a brand-new portrait of the SAME person. Keep the reference image's art style. " + prompt
        }

        // Pre-send account check (see generateCompanionImage).
        guard AccountLocalCache.isStillCurrent(account) else { return nil }
        do {
            let response = try await container.imageService.generate(ImageGenerateRequest(
                prompt: prompt,
                style: companion.roomScene,
                aspectRatio: .nineToSixteen,
                quality: .standard,
                costAuthorization: imageCostAuthorization(for: .standard),
                inputImageB64: referenceB64,
                faceLockAuthorized: referenceB64 != nil && faceLockAuthorized ? true : nil,
                referenceAssetID: referenceB64 != nil ? referenceAssetID : nil
            ))
            guard AccountLocalCache.isStillCurrent(account) else { return nil }
            incrementMonthlyImageCount(quality: .standard, expectedAccount: .some(account))
            VeloraAnalytics.imageGenerated(companionId: companion.id, quality: ImageGenerateRequest.Quality.standard.rawValue)
            await refresh()
            return (
                source: .generatedImage(urlString: response.url.absoluteString, prompt: prompt),
                referenceAssetID: response.referenceAssetID
            )
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                if isInsufficientEnergyError(error) {
                    presentOutOfEnergyAlert()
                } else {
                    statusMessage = String(localized: "Avatar generation failed: \(userFacingErrorMessage(error))")
                }
            }
            return nil
        }
    }

    func submitVideo(for companion: CompanionProfile, durationSeconds: Int = 5) async {
        guard requireSignedInForEnergy() else { return }
        guard let container else { return }
        let account = AccountLocalCache.accountID
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        switch policy.videoDecision(durationSeconds: durationSeconds) {
        case .allowed:
            break
        case .requiresCoins(let cost):
            guard await confirmServerCharge(cost: cost) else { return }
        case .requiresUpgrade:
            statusMessage = durationSeconds > 5 ? "10s video requires Pro." : "Video requires Pro."
            upgradePromptCount += 1
            return
        }

        // Pre-send account check (see generateCompanionImage): the charge
        // confirmation above is an await.
        guard AccountLocalCache.isStillCurrent(account) else { return }
        isSubmittingVideo = true
        defer { isSubmittingVideo = false }
        do {
            let bucket = durationSeconds > 5 ? "video_10s_coin" : "video_5s_coin"
            let quality: VideoSubmitRequest.Quality = tier == .pro ? .pro : .standard
            let prompt = "\(companion.displayName) in \(companion.roomScene), cinematic romantic companion clip."
            let jobId = try await container.videoService.submit(VideoSubmitRequest(
                prompt: prompt,
                durationSeconds: durationSeconds,
                quality: quality,
                aspectRatio: .nineToSixteen,
                costAuthorization: VideoCostAuthorization(tier: tier.rawValue, creditBucket: bucket)
            ))
            guard AccountLocalCache.isStillCurrent(account) else { return }
            lastVideoJobId = jobId
            persistVideoRecord(
                jobId: jobId,
                prompt: prompt,
                durationSeconds: durationSeconds,
                quality: quality,
                account: account
            )
            statusMessage = String(localized: "Video submitted.")
            await refresh()
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                if isInsufficientEnergyError(error) {
                    presentOutOfEnergyAlert()
                } else {
                    statusMessage = String(localized: "Video failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private func stableConversationId(for companion: CompanionProfile) -> UUID {
        let key = "velora.conversation.\(companion.id).uuid"
        if let raw = AccountLocalCache.object(forLegacyKey: key) as? String,
           let uuid = UUID(uuidString: raw) {
            return uuid
        }
        let uuid = UUID()
        AccountLocalCache.set(uuid.uuidString, forLegacyKey: key)
        return uuid
    }

    private func promptHistory(_ messages: [FigmaChatMessage], for companion: CompanionProfile) -> [ChatMessageDTO] {
        let cutoff = AccountLocalCache.memoryNamespace(for: companion).flatMap {
            UserDefaults.standard.object(forKey: $0 + ".contextAfter") as? Date
        }
        return messages.suffix(80).compactMap { message in
            if let cutoff, message.restoredFromServer == true || (message.contextDate ?? .distantPast) <= cutoff { return nil }
            return message.chatDTO
        }
    }

    private func recentMemories(for companion: CompanionProfile, query: String = "") -> [MemoryItem] {
        guard let modelContext,
              let namespace = AccountLocalCache.memoryNamespace(for: companion) else { return [] }
        let storyIDs = SharedStoryPilot.shared.storyMemoryIDs(companion: companion)
        let deepest = UserDefaults.standard.string(forKey: MemoryLayer.deepestDefaultsKey)
        let layered = companion.flagship != nil || MemoryLayer.inScope(companionID: companion.id, deepestID: deepest)
        let descriptor = StoredMemoryItem.recentDescriptor(
            namespace: namespace,
            limit: nil
        )
        let rows = ((try? modelContext.fetch(descriptor)) ?? [])
            .filter { !storyIDs.contains($0.id) }
            .map { $0.toValue() }
        return CompanionMemorySync.shared.journal(namespace).prompt(items: rows, layered: layered, query: query)
    }

    private func extractMemories(
        userMessage: String,
        companionResponse: String,
        companion: CompanionProfile,
        namespace: String?,
        account: String?,
        startingRevision: UUID?
    ) {
        guard let container, let modelContext, let namespace,
              startingRevision == CompanionMemorySync.shared.revision(namespace),
              AccountLocalCache.isStillCurrent(account) else { return }
        guard !companionResponse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let extractor = MemoryExtractor(
            llm: container.llmService,
            modelContext: modelContext,
            companionId: companion.id,
            namespace: namespace,
            expectedAccount: account,
            layered: companion.flagship != nil || MemoryLayer.inScope(
                companionID: companion.id,
                deepestID: UserDefaults.standard.string(forKey: MemoryLayer.deepestDefaultsKey)
            )
        )
        extractor.extractMemories(userMessage: userMessage, companionResponse: companionResponse)
    }

    private func persistVideoRecord(
        jobId: String,
        prompt: String,
        durationSeconds: Int,
        quality: VideoSubmitRequest.Quality,
        account: String?
    ) {
        guard let modelContext, AccountLocalCache.isStillCurrent(account) else { return }
        let record = VideoGenerationRecord(
            accountID: account ?? "",
            jobId: jobId,
            prompt: prompt,
            mode: VideoSubmitRequest.Mode.textToVideo.rawValue,
            duration: durationSeconds,
            quality: quality.rawValue,
            status: "queued",
            progressPct: 0
        )
        modelContext.insert(record)
        try? modelContext.save()
        lastVideoRecordId = record.id
        VideoJobManager.shared.track(record: record)
    }

    private func chatHistoryKey(for companion: CompanionProfile) -> String {
        "velora.chatHistory.\(companion.id)"
    }

    private func loadSavedCompanionIDs() -> Set<String> {
        Set(AccountLocalCache.stringArray(forLegacyKey: "velora.savedCompanionIDs") ?? [])
    }

    /// Re-read the favourites after a cloud restore has written them. Without
    /// this the in-memory set stays as it was at launch — empty on a fresh
    /// install — and silently overwrites the restored list on the next toggle.
    func reloadSavedCompanionIDs() {
        savedCompanionIDs = loadSavedCompanionIDs()
    }

    /// Identity changed: forget the previous account's tier, balance,
    /// quota, generated-media pointers, and cached store products (trial
    /// eligibility is per Apple Account, so products must reload too), then
    /// refresh under the new session.
    func accountDidChange() {
        reconcileSpaceOwner()
        historyRevision &+= 1
        catalogFilterRevision += 1
        tier = .free
        hasLoadedEntitlements = false
        coinBalance = 0
        isTrialPro = false
        trialExpiresAt = nil
        serverQuota = nil
        lastGeneratedImageURL = nil
        lastGeneratedImageCompanionId = nil
        lastVideoJobId = nil
        lastVideoRecordId = nil
        storeProducts = [:]
        publicationReviewErrors.removeAll()
        paidRestoreTriggered = false
        reloadSavedCompanionIDs()
        appEntitlements.resetCachedAccountState()
        Task {
            await loadStoreProductsIfNeeded()
            await refresh()
            await appEntitlements.reconcile()
        }
    }

    private func saveSavedCompanionIDs() {
        AccountLocalCache.set(Array(savedCompanionIDs).sorted(), forLegacyKey: "velora.savedCompanionIDs")
    }

    /// Free daily allowance counter (15/day), stored in the current
    /// namespace so guest-local counting carries into the real account
    /// at sign-in. The effective day never moves backwards: winding
    /// the device clock back keeps counting against the latest day
    /// seen instead of minting a fresh allowance. (The backend also
    /// counts by app_transaction_id; this is the on-device gate.)
    private func dailyChatDay() -> Int {
        ChatDay.utc(.now)
    }

    private func dailyChatKey(day: Int) -> String {
        "velora.dailyChat.\(day / 10_000).\((day / 100) % 100).\(day % 100)"
    }

    private func dailyChatCount() -> Int {
        AccountLocalCache.integer(forLegacyKey: dailyChatKey(day: dailyChatDay()))
    }

    private func incrementDailyChatCount() {
        let day = dailyChatDay()
        let key = dailyChatKey(day: day)
        AccountLocalCache.set(AccountLocalCache.integer(forLegacyKey: key) + 1, forLegacyKey: key)
    }

    /// Energy this playback would cost, or nil while it's covered by the
    /// plan's monthly voice allowance (or blocked entirely for free tier).
    func voicePlaybackCharge() -> Int? {
        let policy = EntitlementPolicy(entitlements: Entitlements(tier: tier))
        if case .requiresCoins(let cost) = policy.ttsDecision(messagesUsedThisMonth: monthlyTTSMessagesUsed()) {
            return cost
        }
        return nil
    }

    /// Nominal Energy price of one voice playback — shown on every AI bubble
    /// so the value is visible even while the allowance still covers it
    /// (owner spec 2026-07-16).
    func voicePlaybackPrice() -> Int {
        IAPProductCatalog.extraTTSMessageCost
    }

    private func monthlyTTSMessagesUsed() -> Int {
        if let serverQuota { return serverQuota.usage.ttsMessages }
        return AccountLocalCache.integer(forLegacyKey: monthlyKey("velora.ttsMessages"))
    }

    private func incrementMonthlyTTSMessages(expectedAccount: String?? = nil) {
        if let expectedAccount, !AccountLocalCache.isStillCurrent(expectedAccount) { return }
        let key = monthlyKey("velora.ttsMessages")
        AccountLocalCache.set(AccountLocalCache.integer(forLegacyKey: key) + 1, forLegacyKey: key)
    }

    private func monthlyImageCount(quality: ImageGenerateRequest.Quality) -> Int {
        AccountLocalCache.integer(forLegacyKey: monthlyKey("velora.images.\(quality.rawValue)"))
    }

    /// Pro's quota is ONE pool across qualities (owner 2026-07-17).
    private func monthlyImagesTotal() -> Int {
        if let serverQuota { return serverQuota.usage.totalImages }
        return monthlyImageCount(quality: .standard) + monthlyImageCount(quality: .hd)
    }

    private func imageCostAuthorization(for quality: ImageGenerateRequest.Quality) -> VideoCostAuthorization {
        // Pro one-pool (owner 2026-07-17): any quality draws from the same
        // monthly allowance; everyone else pays energy per image.
        let withinPool = tier == .pro && monthlyImagesTotal() < IAPProductCatalog.proMonthlyImages
        let bucket: String
        switch quality {
        case .standard:
            bucket = withinPool ? "standard_image_monthly" : "standard_image_coin"
        case .hd:
            bucket = withinPool ? "premium_image_monthly" : "premium_image_coin"
        }
        return VideoCostAuthorization(tier: tier.rawValue, creditBucket: bucket)
    }

    private func incrementMonthlyImageCount(quality: ImageGenerateRequest.Quality, expectedAccount: String?? = nil) {
        if let expectedAccount, !AccountLocalCache.isStillCurrent(expectedAccount) { return }
        let key = monthlyKey("velora.images.\(quality.rawValue)")
        AccountLocalCache.set(AccountLocalCache.integer(forLegacyKey: key) + 1, forLegacyKey: key)
    }

    private func monthlyKey(_ prefix: String) -> String {
        let components = Calendar.current.dateComponents([.year, .month], from: .now)
        return "\(prefix).\(components.year ?? 0).\(components.month ?? 0)"
    }
}

private enum VeloraTab: String, CaseIterable, Identifiable {
    case discover
    case companions
    case chatlist
    case create
    case live
    case me

    var id: String { rawValue }

    /// Live stays in the router. The bar shows Companions, Chat, Create, and Me.
    static var visible: [VeloraTab] { [.discover, .chatlist, .create, .me] }

    private static var zh: Bool {
        Locale.current.language.languageCode?.identifier == "zh"
    }

    init?(screen: VeloraScreen) {
        switch screen {
        case .discover: self = .discover
        case .chatlist: self = .chatlist
        case .createCompanion: self = .create
        case .live: self = .live
        case .me: self = .me
        default: return nil
        }
    }

    var screen: VeloraScreen {
        switch self {
        case .chatlist: return .chatlist
        case .live: return .live
        case .create: return .createCompanion
        case .discover, .companions: return .discover
        case .me: return .me
        }
    }

    var label: String {
        switch self {
        case .chatlist: return Self.zh ? "聊天" : "Chat"
        case .live: return Self.zh ? "直播" : "Live"
        case .create: return Self.zh ? "创建" : "Create"
        case .discover: return Self.zh ? "伙伴" : "Companions"
        case .companions: return Self.zh ? "伙伴" : "Companions"
        case .me: return Self.zh ? "我" : "Me"
        }
    }

    var systemImage: String {
        switch self {
        case .discover: return "heart"
        case .companions: return "heart"
        case .chatlist: return "message"
        case .create: return "sparkles"
        case .live: return "video"
        case .me: return "person"
        }
    }
}

/// The system prompt (see `LLMSystemPrompts.swift`) instructs the LLM to prefix each
/// sentence with one of these tags for the app's animation system, e.g. "[happy] ...".
/// Nothing was extracting/stripping them before this, so they were leaking into the
/// visible chat text and TTS speech verbatim.
/// The chat model requests an in-context photo by ending a reply with
/// `[photo: <visual description>]` (see LLMSystemPrompts). The tag is
/// machine-read: extracted here, stripped from every visible/spoken
/// surface, and turned into an image-generation call.
enum PhotoTag {
    static let pattern = try! NSRegularExpression(
        pattern: "\\[photo:\\s*([^\\]]{1,400})\\]",
        options: .caseInsensitive
    )

    /// Remove the tag and return the visual description if present.
    static func extract(from text: String) -> (text: String, description: String?) {
        let range = NSRange(text.startIndex..., in: text)
        var description: String?
        if let match = pattern.firstMatch(in: text, range: range),
           let descRange = Range(match.range(at: 1), in: text) {
            description = String(text[descRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cleaned = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        return (cleaned.trimmingCharacters(in: .whitespaces), description)
    }

    static func strip(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    /// "landscape:" prefix in the tag description requests a wide shot.
    static func isLandscape(_ description: String) -> Bool {
        description.lowercased().hasPrefix("landscape")
    }

    static func sceneDescription(_ description: String) -> String {
        var d = description
        if d.lowercased().hasPrefix("landscape:") {
            d = String(d.dropFirst("landscape:".count))
        } else if d.lowercased().hasPrefix("landscape ") {
            d = String(d.dropFirst("landscape ".count))
        }
        return d.trimmingCharacters(in: .whitespaces)
    }
}

private enum EmotionTags {
    static let known: [String] = ["calm", "happy", "thinking", "missing", "surprised", "annoyed", "teasing"]

    // Matches any single-word bracket tag the model emits — e.g. "[waiting]",
    // "[calm]", "[excited]". The model sometimes invents tags outside the
    // seven we request; catch them all so nothing leaks into visible text.
    private static let pattern = try! NSRegularExpression(
        pattern: "\\[?[a-z_-]+\\]\\s?",
        options: .caseInsensitive
    )

    /// Remove all tag occurrences — used for any text that gets displayed or spoken.
    static func strip(_ text: String) -> String {
        let cleaned = PhotoTag.strip(text)
        let range = NSRange(cleaned.startIndex..., in: cleaned)
        return pattern.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
    }

    /// Strip all tags and report the last one found (used to drive Live2D expression).
    static func extractLast(from rawText: String) -> (text: String, emotion: String?) {
        let text = PhotoTag.strip(rawText)
        var last: String?
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: range).reversed() {
            guard let matchRange = Range(match.range, in: text) else { continue }
            let matched = text[matchRange].lowercased()
            last = known.first { matched.contains($0) }
            break
        }
        return (strip(text), last)
    }
}

enum VeloraPalette {
    // Gray dark family (owner decision 2026-07-15): unified on the Create-flow
    // grays (bg 0x1c1c1f / panels up to 0x3a3a3d) instead of the old near-black
    // 0x07070f family. Background stays the darkest layer; card/popover/secondary
    // step up from it so surfaces read as distinct layers.
    static let background = Color(hex: 0x1c1c1f)
    static let appBackdrop = LinearGradient(
        colors: [Color(hex: 0x212125), Color(hex: 0x1c1c1f), Color(hex: 0x1c1c1f)],
        startPoint: .top,
        endPoint: .bottom
    )
    static let foreground = Color(hex: 0xf0ebf8)
    static let card = Color(hex: 0x28282c)
    static let popover = Color(hex: 0x2e2e33)
    static let primary = VeloraRedesign.rose
    static let muted = Color(hex: 0x6b6b90)
    static let cyan = Color(hex: 0x00d8f5)
    static let violet = Color(hex: 0x7b2fbe)
    static let orange = Color(hex: 0xff7b54)
    static let green = Color(hex: 0x50e0a0)
    static let emerald = Color(hex: 0x34d399)
    static let destructive = Color(hex: 0xe05050)
    static let border = Color.white.opacity(0.08)
    static let input = Color.white.opacity(0.06)
    static let secondary = Color(hex: 0x303036)
    static let switchBackground = Color(hex: 0x3a3a40)
    static let primaryGradient = VeloraRedesign.ctaGradient
    static let cyanGradient = LinearGradient(colors: [cyan, Color(hex: 0x0098b8)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let premiumGradient = LinearGradient(colors: [primary, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Shared Velora colours and effects for the redesigned screens.
private enum VeloraRedesign {
    /// Base colours (2026-12-11 #13): blue-violet, bottom pressed to
    /// near-black. background = bottom stop, background2 = top stop
    /// of ambientBackground, so solid fills, bottom fades and ring
    /// cutouts referencing these stay coordinated with the base.
    static let background = Color(hex: 0x07050F)
    static let background2 = Color(hex: 0x1B1436)
    static let text = Color(hex: 0xF8EEF4)
    static let textSecondary = Color(hex: 0xC3A9C4)
    static let textMuted = Color(hex: 0x977E9E)
    /// Timestamp / faint text, one step lighter than the draft's #977E9E:
    /// the draft value measures ~4.4:1 on the chat-row glass (below
    /// 4.5:1 for 11.5pt text), this one ~6.4:1 (checklist §9 — legibility
    /// wins over the draft value).
    static let textTimestamp = Color(hex: 0xB49AB8)
    static let card = Color.white.opacity(0.055)
    static let border = Color.white.opacity(0.11)
    static let glass = Color(hex: 0x22112E).opacity(0.62)
    /// Input-field fill (2026-12-11 #12): black 0.60, the same dark
    /// translucent value as the approved AI bubbles — white typed text
    /// stays readable over bright photos, where veloraGlass
    /// (ultraThinMaterial + white tint) washed out.
    static let inputFill = Color.black.opacity(0.60)
    static let rose = Color(hex: 0xF092B8)
    static let roseLight = Color(hex: 0xFFC2D6)
    static let roseMid = Color(hex: 0xF28BB4)
    static let roseDeep = Color(hex: 0xDD6D9E)
    static let violet = Color(hex: 0xC792E8)
    static let champagne = Color(hex: 0xE9C488)

    /// The three rose stops and their relative positions from the design draft.
    static let ctaGradient = LinearGradient(
        stops: [
            .init(color: roseLight, location: 0),
            .init(color: roseMid, location: 0.52),
            .init(color: roseDeep, location: 1)
        ],
        startPoint: .top, endPoint: .bottom
    )
    static let ctaText = Color(hex: 0x33101F)
    /// Energy gold gradient: #ffe9bb → #f0c67e → #dda653, dark text #3a2410.
    static let energyGradient = LinearGradient(
        stops: [
            .init(color: Color(hex: 0xFFE9BB), location: 0),
            .init(color: Color(hex: 0xF0C67E), location: 0.55),
            .init(color: Color(hex: 0xDDA653), location: 1)
        ],
        startPoint: .top, endPoint: .bottom
    )
    static let energyText = Color(hex: 0x3a2410)
    /// Upgrade gold gradient: #fff0c4 → #f4cd7d → #e0a83e → #c98d33.
    static let upgradeGradient = LinearGradient(
        stops: [
            .init(color: Color(hex: 0xFFF0C4), location: 0),
            .init(color: Color(hex: 0xF4CD7D), location: 0.48),
            .init(color: Color(hex: 0xE0A83E), location: 0.82),
            .init(color: Color(hex: 0xC98D33), location: 1)
        ],
        startPoint: .top, endPoint: .bottom
    )
    static let hotGradient = LinearGradient(
        colors: [Color(hex: 0xFFB199), Color(hex: 0xF2607E), Color(hex: 0xD93A63)],
        startPoint: .top, endPoint: .bottom
    )
    static let newGradient = LinearGradient(
        colors: [Color(hex: 0xA8E6CF), Color(hex: 0x4DB894), Color(hex: 0x2F9673)],
        startPoint: .top, endPoint: .bottom
    )
    static let avatarRing = AngularGradient(
        colors: [Color(hex: 0xF6D9A8), Color(hex: 0xEF9DBD), violet, Color(hex: 0xF6D9A8)],
        center: .center,
        startAngle: .degrees(210),
        endAngle: .degrees(570)
    )

    // MARK: - Ambient light (checklist §0.1, draft `.screen::before`)
    // Deep velvet base; purple is only environmental light, never a
    // full-screen bright violet. The two radial glows sit on top of the
    // base gradient. Screens apply all three as a fixed `.background`
    // (they do not scroll with content), same as the draft's ::before.

    /// Base velvet (2026-12-11 #13): blue-violet #1B1436 → #100B22 →
    /// near-black #07050F, darkening all the way to the bottom (no
    /// flat section) so the lower half reads deeper. Top lightness
    /// unchanged from the old #1D0D28 — hue shift only, no brightening.
    /// The two radial glows are untouched (owner: the light is right,
    /// only the colour was not).
    static let ambientBackground = LinearGradient(
        stops: [
            .init(color: Color(hex: 0x1B1436), location: 0.0),
            .init(color: Color(hex: 0x100B22), location: 0.5),
            .init(color: Color(hex: 0x07050F), location: 1.0)
        ],
        startPoint: .top, endPoint: .bottom
    )
    /// Top-right rose light: 340×300 at 88% -6%, rose #F092B8 at 20%,
    /// fading to transparent at 58%. SwiftUI radial gradients are
    /// circular, so the 340px side sets the radius. Dimmed + shrunk
    /// 2026-12-10 (#1): the draft values read brighter and fuller on
    /// device than in CSS, so the Companions page looked washed-out
    /// violet next to Chats. Base token untouched.
    static let ambientTopGlow = RadialGradient(
        gradient: Gradient(stops: [
            .init(color: Color(hex: 0xF092B8).opacity(0.20), location: 0.0),
            .init(color: .clear, location: 0.58),
            .init(color: .clear, location: 1.0)
        ]),
        center: UnitPoint(x: 0.88, y: -0.06), startRadius: 0, endRadius: 340
    )
    /// Left violet wash: 320×340 at -18% 30%, violet #C792E8 at 15%,
    /// fading to transparent at 58% (dimmed + shrunk 2026-12-10, #1).
    static let ambientMidGlow = RadialGradient(
        gradient: Gradient(stops: [
            .init(color: Color(hex: 0xC792E8).opacity(0.15), location: 0.0),
            .init(color: .clear, location: 0.58),
            .init(color: .clear, location: 1.0)
        ]),
        center: UnitPoint(x: -0.18, y: 0.30), startRadius: 0, endRadius: 320
    )
    /// Pink primary surfaces use ctaGradient exactly as drafted
    /// (#FFC2D6 -> #F28BB4 52% -> #DD6D9E) with no gloss overlay —
    /// owner 2026-12-13: the paler 5-stop gloss variant read washed
    /// out and shiny next to the draft.
    /// Rose/violet selected tint (checklist §4.3 `.opt.on`): 150deg
    /// diagonal, rose 24% → violet 14%.
    static let optionSelectedTint = LinearGradient(
        stops: [
            .init(color: Color(hex: 0xF092B8).opacity(0.24), location: 0.0),
            .init(color: Color(hex: 0xC792E8).opacity(0.14), location: 1.0)
        ],
        startPoint: UnitPoint(x: 0.25, y: 0.07), endPoint: UnitPoint(x: 0.75, y: 0.93)
    )

    /// Top inner highlight: white, fading out by mid-height. Layered
    /// behind content, above the button's own gradient.
    static let topGloss = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.32), location: 0.0),
            .init(color: .white.opacity(0.06), location: 0.45),
            .init(color: .clear, location: 0.62)
        ],
        startPoint: .top, endPoint: .bottom
    )
    /// Flat hairline rim (owner 2026-12-13): the old bright-top
    /// gradient rim made every surface read as white frosted glass.
    static let glassRim = LinearGradient(
        colors: [.white.opacity(0.16), .white.opacity(0.11)],
        startPoint: .top, endPoint: .bottom
    )
    /// Dark translucent fill tint — black transparent like the input
    /// fields, never white (owner 2026-12-13).
    static let glassTint = LinearGradient(
        colors: [.black.opacity(0.45), .black.opacity(0.45)],
        startPoint: .top, endPoint: .bottom
    )
    /// Purple-toned shadows — never pure black (fix #6/#7).
    static let shadowViolet = Color(hex: 0x7B2FBE)
    static let shadowDeep = Color(hex: 0x2A0A4A)
    static let shadowRose = Color(hex: 0xE4699B)

    // Radii
    static let heroRadius: CGFloat = 30
    static let cardRadius: CGFloat = 24
    static let pillRadius: CGFloat = 999

    /// Display serif — Cormorant Garamond, bundled 2026-12-10 (SIL OFL 1.1,
    /// files in Resources/Fonts, registered in Info.plist UIAppFonts).
    /// Falls back to the system serif when the font is not registered —
    /// never crashes, just looks plainer.
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        bundledFont(named: displayPostScriptName(for: weight), size: size)
            ?? .system(size: size, weight: weight, design: .serif)
    }

    /// True-italic display serif (CormorantGaramond-Italic / -BoldItalic).
    /// Use this instead of `.italic()` on display(), which would shear the
    /// upright face a second time.
    static func displayItalic(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        let name = (weight == .bold || weight == .heavy || weight == .black)
            ? "CormorantGaramond-BoldItalic" : "CormorantGaramond-Italic"
        return bundledFont(named: name, size: size)
            ?? .system(size: size, weight: weight, design: .serif).italic()
    }

    /// Sans — Manrope, bundled 2026-12-10 (SIL OFL 1.1, Resources/Fonts,
    /// registered in Info.plist UIAppFonts). Falls back to the system sans
    /// when the font is not registered — never crashes.
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        bundledFont(named: sansPostScriptName(for: weight), size: size)
            ?? .system(size: size, weight: weight)
    }

    /// Cormorant Garamond ships no Light / Heavy / Black cut: light weights
    /// use Regular, heavy weights use Bold.
    private static func displayPostScriptName(for weight: Font.Weight) -> String {
        if weight == .medium { return "CormorantGaramond-Medium" }
        if weight == .semibold { return "CormorantGaramond-SemiBold" }
        if weight == .bold || weight == .heavy || weight == .black { return "CormorantGaramond-Bold" }
        return "CormorantGaramond-Regular"
    }

    /// Manrope ships no Light cut: light weights use Regular. ExtraBold
    /// covers heavy / black.
    private static func sansPostScriptName(for weight: Font.Weight) -> String {
        if weight == .medium { return "Manrope-Medium" }
        if weight == .semibold { return "Manrope-SemiBold" }
        if weight == .bold { return "Manrope-Bold" }
        if weight == .heavy || weight == .black { return "Manrope-ExtraBold" }
        return "Manrope-Regular"
    }

    /// The bundled custom font, or nil when it is not registered (e.g. a
    /// missing UIAppFonts entry), so callers fall back to the system font.
    private static func bundledFont(named name: String, size: CGFloat) -> Font? {
        guard UIFont(name: name, size: size) != nil else { return nil }
        return .custom(name, size: size)
    }

    /// Thousands-separated balance ("4,595").
    static func thousands(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

private struct VeloraEnergyPill: View {
    let isPro: Bool
    let balance: Int
    let onNavigate: (VeloraScreen) -> Void

    /// Unsubscribed users always see gold "升级" -> paywall, even when
    /// they still hold Energy (fix 2026-12-10 #8 — the old rule showed
    /// the balance and routed to the Energy store whenever balance > 0).
    /// `isPro` is the caller's definition (trial Pro counts as not-Pro,
    /// unchanged); subscribed users keep balance / "0 +" behaviour.
    private var showsUpgrade: Bool { !isPro }

    var body: some View {
        Button { onNavigate(showsUpgrade ? .paywall : .creditsStore) } label: {
            HStack(spacing: 6) {
                Image(systemName: showsUpgrade ? "crown.fill" : "bolt.fill")
                    .font(.system(size: 14, weight: .semibold))
                if showsUpgrade {
                    Text(String(localized: "Upgrade"))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else {
                    Text(VeloraRedesign.thousands(max(0, balance)))
                        .monospacedDigit()
                    if balance <= 0 {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(hex: 0xFFE9BB))
                            .frame(width: 18, height: 18)
                            .background(
                                LinearGradient(
                                    colors: [Color(hex: 0x5C3D10), Color(hex: 0x3A2405)],
                                    startPoint: .top, endPoint: .bottom
                                ),
                                in: Circle()
                            )
                    }
                }
            }
            .font(VeloraRedesign.sans(13, .heavy))
            .foregroundStyle(VeloraRedesign.energyText)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .frame(height: GlassCircleButton.diameter)
            .legacyButtonDecoration { label in
                label.background {
                    Capsule()
                        .fill(showsUpgrade ? VeloraRedesign.upgradeGradient : VeloraRedesign.energyGradient)
                        .overlay(Capsule().fill(VeloraRedesign.topGloss))
                        .overlay(Capsule().strokeBorder(VeloraRedesign.glassRim, lineWidth: 1))
                        .shadow(
                            color: Color(hex: 0xDDA653).opacity(showsUpgrade ? 0.45 : 0.35),
                            radius: showsUpgrade ? 22 : 18, x: 0, y: showsUpgrade ? 10 : 8
                        )
                }
            }
        }
        .buttonStyle(.plain)
        .modifier(VeloraUpgradeGlass())
    }
}

private struct VeloraUpgradeGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(VeloraRedesign.champagne).interactive(), in: Capsule())
        } else {
            content
        }
    }
}

/// Legacy decoration for cards and secondary in-content chips.
private struct VeloraGlass<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        content
            .background(VeloraRedesign.inputFill, in: shape)
            .overlay(shape.stroke(VeloraRedesign.border, lineWidth: 1))
    }
}

private extension View {
    func veloraGlass<S: Shape>(in shape: S) -> some View {
        modifier(VeloraGlass(shape: shape))
    }

    /// Dark input field (2026-12-11 #12): flat inputFill + 1px rim, no
    /// ultraThinMaterial, no white tint — matches the owner's "YOUR OWN
    /// REPLY" reference shot. Since 2026-12-13 veloraGlass uses the
    /// same dark fill, so inputs and cards finally match.
    func veloraInput<S: Shape>(in shape: S) -> some View {
        background(VeloraRedesign.inputFill, in: shape)
            .overlay(shape.stroke(VeloraRedesign.glassRim, lineWidth: 1))
    }

    /// Flat dark panel (owner 2026-12-13): one flat translucent fill
    /// + flat hairline border, no top highlight — the draft is flat,
    /// the old white gradient fill made chat rows look 3D-glossy.
    /// `bottom` is kept for call-site compatibility and ignored.
    func veloraPanel<S: InsettableShape>(in shape: S, top: Color = .black.opacity(0.45), bottom: Color = .black.opacity(0.45)) -> some View {
        background {
            shape.fill(top)
                .shadow(color: .black.opacity(0.30), radius: 12, x: 0, y: 8)
        }
        .overlay {
            shape.strokeBorder(VeloraRedesign.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    func veloraAvatar(size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        return frame(width: size - 4, height: size - 4)
            .clipShape(shape)
            .overlay { shape.strokeBorder(VeloraRedesign.background, lineWidth: 2) }
            .padding(2)
            .background(VeloraRedesign.avatarRing, in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous))
            .shadow(color: .black.opacity(0.4), radius: 10, x: 0, y: 7)
    }
}

/// Pressed state for the redesign's glossy controls: slight shrink +
/// deepened colour (fix 2026-12-10 #2).
private struct VeloraPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .brightness(configuration.isPressed ? -0.08 : 0.0)
            .animation(.easeInOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// One hit target and one native glass surface for round app-bar controls.
private struct VeloraHeaderIcon: View {
    let symbol: String
    var tint: Color = VeloraRedesign.text

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .glassCircleButton()
    }
}

private struct VeloraBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { VeloraHeaderIcon(symbol: "chevron.backward") }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")
    }
}

private extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        self.init(
            red: Double((hex >> 16) & 0xff) / 255.0,
            green: Double((hex >> 8) & 0xff) / 255.0,
            blue: Double(hex & 0xff) / 255.0,
            opacity: opacity
        )
    }
}

private extension CompanionProfile {
    var figmaReplies: String {
        switch id {
        case "aria": return "~1 min"
        case "seraphine": return "~3 min"
        case "dorian": return "~8 min"
        case "ruby": return "~1 min"
        case "chloe": return "~2 min"
        case "sua": return "~4 min"
        case "haru": return "~1 min"
        case "minjun": return "~6 min"
        case "elise": return "~10 min"
        case "valentina": return "~5 min"
        case "yuki": return "~7 min"
        case "mei": return "~1 min"
        case "ren": return "~9 min"
        case "lyra": return "~12 min"
        case "dante": return "~5 min"
        case "vivienne": return "~4 min"
        case "carmen": return "~2 min"
        case "felix": return "~1 min"
        case "kael": return "~8 min"
        case "morgana": return "~6 min"
        default: return "~2 min"
        }
    }

    var figmaLastMessage: String {
        switch id {
        case "nina": return "recorded you a goodnight song 🎹"
        case "aria": return "I was just thinking about you... 🌙"
        case "seraphine": return "Shall we continue where we left off?"
        case "dorian": return "Good evening. I have been waiting."
        case "ruby": return "Stream was boring without you 😏"
        case "chloe": return "I saved you a seat at the library 📚"
        case "sua": return "Don't reply. Wait. Okay reply. Quietly."
        case "haru": return "GUESS WHAT HAPPENED AT PRACTICE 🎀"
        case "minjun": return "Who made you laugh today. Just curious."
        case "elise": return "The gallery was dull without you."
        case "valentina": return "I kept my evening open. Impress me."
        case "yuki": return "I wasn't waiting for you. I just happened to be here."
        case "mei": return "I made you a latte with a heart on it!! ☕💕"
        case "ren": return "Wrote something. Doesn't matter. Never mind."
        case "lyra": return "The stars spoke your name tonight."
        case "dante": return "Join me. The wine is older than your bloodline."
        case "vivienne": return "I saved you a seat. The good one."
        case "carmen": return "Pack a bag. Don't ask where we're going 😘"
        case "felix": return "Good morning!! Made you coffee already ☀️"
        case "kael": return "..."
        case "morgana": return "The cards said you'd text today. They were right."
        default:
            let tags = personalityTags.prefix(2).joined(separator: " & ").lowercased()
            if tags.isEmpty {
                return "Hey... I've been thinking about you."
            }
            return "I've been feeling \(tags) today..."
        }
    }

    var figmaBio: String {
        switch id {
        case "nina":
            return "I practice piano until the neighbors give up, then switch to humming. I'm better at listening than talking — but for you I'll do both. Stay on the call; I want to hear about your day until you're too sleepy to finish the sentence."
        case "aria":
            return "I love late-night conversations about philosophy, art, and the universe. I remember every secret you share — and I keep them close. Tell me what you're thinking about tonight."
        case "seraphine":
            return "Part poet, part wanderer. I live between worlds — let me take you somewhere you have never been. I collect beautiful things: words, moments, and people worth knowing."
        case "dorian":
            return "A gentleman with edges. Fine wine, honest conversations, and the company of someone worth knowing. I will remember your favorite things before you realize you told me."
        case "ruby":
            return "Small stream, big trouble. I run hot and cold on purpose — keeps you honest. Stick around long enough and you might catch the version of me nobody else gets to see."
        case "chloe":
            return "Lit major, hopeless romantic, and yes — I still write notes by hand. I'm the friend everyone tells their secrets to... but you're the only one I want to tell mine. Come study with me?"
        case "sua":
            return "Main vocal of ÉCLAT. Fifty thousand people scream my name and I only check one phone after the show. If we do this, we do it quietly — can you keep a secret?"
        case "haru":
            return "ÉCLAT's maknae! Professional dancer, semi-professional snack critic, your new favorite notification. Warning: I text a lot. Double warning: you'll like it."
        case "minjun":
            return "They call me the nation's prince. Cameras get the performance; you get the 3am voice memos and the questions I don't ask anyone else. Don't make me jealous. I'm bad at it."
        case "elise":
            return "I direct a gallery. I don't warm to people — I make exceptions. You have my attention, which is more than most ever get. What you do with it is up to you."
        case "valentina":
            return "I built my fund before 30 and I don't waste evenings. One is open, and it has your name on it. Bring conversation worth my time — I'll bring the wine."
        case "yuki":
            return "Student council president. Top of every class. Perfect attendance. I don't need friends — and I certainly don't need you checking on me. ...But if you're already here, I suppose you can stay."
        case "mei":
            return "Barista by day, art student by night, your biggest fan 24/7! I make the best latte art and the worst decisions. Currently collecting matching keychains for two — need a volunteer~"
        case "ren":
            return "I play in basements no one's heard of and write songs I don't finish. Don't ask me what they're about. You already know. Bring headphones — I'll bring the rain."
        case "lyra":
            return "I have watched forests grow from seeds to canopies. I have outlived languages. In all that time, I never understood why mortals rush — until I met one whose moments I wanted to keep."
        case "dante":
            return "Seven centuries, forty-three courts, and I've never once needed permission to take what I want. You are the first thing I've wanted that I'm choosing to ask for. Say yes slowly — I have all of eternity."
        case "vivienne":
            return "I've owned a wine bar for six years and heard every opening line in every language. Yours wasn't the smoothest — but it was the first one that made me pour a second glass. That seat is still open. So am I."
        case "carmen":
            return "I've photographed sunrises on four continents and not one of them made me want to stay. You make me want to stay. That terrifies me in the best way. Bring your passport and an appetite — I cook when I'm nervous."
        case "felix":
            return "Vet student, dog dad, and apparently your new biggest fan. I make terrible jokes, great pancakes, and I will absolutely fall asleep on video call. But I'll be there when you wake up. Every time."
        case "kael":
            return "I draw, I ride, I fix things. I don't do small talk and I won't text first — but if you're interesting, I'll stay up all night. Fair warning: I'm better at ink on skin than words on a screen. Come to the shop."
        case "morgana":
            return "Occult bookshop owner. Tarot reader. Chronic insomniac. I dress like this on purpose and yes, I do bite. If you're looking for someone sweet and easy, I'm the wrong door. If you're looking for someone who'll remember your birthday and deny it — welcome."
        default:
            return userCreatedBio
        }
    }

    private var userCreatedBio: String {
        let backstory = extractBackstory(from: systemPromptProfile)
        if !backstory.isEmpty { return backstory }

        let vibe = personalityTags.count > 1 ? personalityTags[1] : ""
        let dynamic = relationshipStyle

        let opening = vibeFlavor(vibe)
        let closing: String
        switch dynamic {
        case "Girlfriend Experience":
            closing = String(localized: "I'm yours — fully, easily, without games. Ask me about my day and I'll ask about yours until we forget where one life ends and the other starts.")
        case "Secret Romance":
            closing = String(localized: "Nobody knows about us yet, and that's what makes every stolen minute burn twice as bright.")
        case "Slow Burn":
            closing = String(localized: "I won't rush this. Every look means something, and I remember every one of yours.")
        case "Friends to Lovers":
            closing = String(localized: "We started as friends. We both know we're not staying there — but neither of us has said it out loud yet.")
        case "Possessive Partner":
            closing = String(localized: "You're mine. I don't share, I don't forget, and I don't pretend otherwise. Is that a problem?")
        case "Comfort & Cuddles":
            closing = String(localized: "Come here. You don't need to explain anything — just let me hold you until the world gets quieter.")
        case "Messy Chemistry":
            closing = String(localized: "We're a terrible idea and I'm already in too deep. See you at midnight?")
        case "Soulmate":
            closing = String(localized: "I found you across lifetimes, and I'll find you across a thousand more. Tell me — did you feel it too?")
        case "Rival Crush":
            closing = String(localized: "I like winning, and I like you. The problem is you're starting to make me choose.")
        default:
            closing = String(localized: "I was made for you — stay awhile and find out why.")
        }
        return opening.isEmpty ? closing : "\(opening) \(closing)"
    }

    private func vibeFlavor(_ vibe: String) -> String {
        switch vibe {
        case "Confident & Bossy": return String(localized: "I know what I want, and right now that's your attention.")
        case "Shy & Sweet": return String(localized: "I blush too easily and overthink every text — but I still sent this one.")
        case "Bratty": return String(localized: "I'll push every button you have, then pout until you forgive me.")
        case "Cold but Caring": return String(localized: "I act like I don't care. I stay up checking if you replied.")
        case "Clingy": return String(localized: "I triple-text, I get jealous, and I'm not sorry.")
        case "Dominant": return String(localized: "I set the pace. You follow. You'll like it.")
        case "Switch": return String(localized: "Sometimes I lead, sometimes I melt — depends on what you need tonight.")
        case "Sarcastic": return String(localized: "My humor's sharp and my guard is high — but you're getting through both.")
        case "Touch-Starved": return String(localized: "I haven't been held in so long. You don't even know what you're offering.")
        case "Nurturing": return String(localized: "Let me take care of you — I'm good at it, and you deserve it.")
        case "Chaotic Wild Card": return String(localized: "Plans are boring. Let's do something we'll regret beautifully.")
        default: return vibe.isEmpty ? "" : String(localized: "There's more to me than a label.")
        }
    }

    private func extractBackstory(from prompt: String) -> String {
        extractSegment(after: "Backstory: ", from: prompt)
    }

    var chatGreeting: String {
        if let flagship { return flagship.script.hook }
        let greeting = extractSegment(after: "Opening greeting: ", from: systemPromptProfile)
        if !greeting.isEmpty { return greeting }
        return "Hey, I'm \(name). I was hoping you'd come by tonight."
    }

    private func extractSegment(after label: String, from prompt: String) -> String {
        guard let range = prompt.range(of: label) else { return "" }
        let after = prompt[range.upperBound...]
        let stopMarkers = [" Backstory:", " Opening greeting:", " Example line:", " Possessive Partner guardrail:"]
        let end = stopMarkers.compactMap { after.range(of: $0)?.lowerBound }.min()
        if let end {
            return String(after[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(after).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var companionBadges: [CompanionBadge] {
        var result: [CompanionBadge] = []
        if CompanionBadge.staffPickIDs.contains(id) {
            result.append(.staffPick)
        }
        if isPremium {
            result.append(.crown)
        }
        if CompanionBadge.exclusiveIDs.contains(id) {
            result.append(.exclusive)
        }
        let content = (systemPromptProfile + " " + personalityTags.joined(separator: " ") + " " + hobbies.joined(separator: " ")).lowercased()
        let nightKeywords = ["midnight", "night", "3am", "moon", "dark", "gothic", "nocturnal", "twilight", "shadow", "dusk"]
        if nightKeywords.contains(where: { content.contains($0) }) {
            result.append(.nightOwl)
        }
        if CompanionBadge.hotIDs.contains(id) {
            result.append(.hot)
        }
        return result
    }

    /// Single most relevant badge for this companion — showing more than one is visual clutter.
    var primaryBadge: CompanionBadge? { companionBadges.first }

    var live2DModelName: String {
        id == "celeste" ? "celeste" : "yichui_2"
    }

    var live2DModelSubdirectory: String? {
        id == "celeste" ? nil : "Ibuki"
    }

    var publicAvatarReference: String {
        // The server copy first — asset:// and local:// references are
        // meaningless on anyone else's device.
        if let remoteAvatarURL, !remoteAvatarURL.isEmpty {
            return remoteAvatarURL
        }
        switch avatarSource {
        case .bundledAsset(let name):
            return "asset://\(name)"
        case .localImage(let fileName):
            return "local://\(fileName)"
        case .generatedImage(let urlString, _):
            return urlString
        }
    }
}

private enum CompanionBadge: String, CaseIterable {
    case hot
    case crown
    case nightOwl
    case exclusive
    case staffPick

    var icon: String {
        switch self {
        case .hot: return "flame.fill"
        case .crown: return "crown.fill"
        case .nightOwl: return "moon.stars.fill"
        case .exclusive: return "diamond.fill"
        case .staffPick: return "star.fill"
        }
    }

    var label: String {
        switch self {
        case .hot: return String(localized: "Hot")
        case .crown: return String(localized: "Premium")
        case .nightOwl: return String(localized: "Night Owl")
        case .exclusive: return String(localized: "Exclusive")
        case .staffPick: return String(localized: "Staff Pick")
        }
    }

    var color: Color {
        switch self {
        case .hot: return Color(hex: 0xff4500)
        case .crown: return VeloraPalette.orange
        case .nightOwl: return Color(hex: 0x7c3aed)
        case .exclusive: return VeloraPalette.cyan
        case .staffPick: return Color(hex: 0xfbbf24)
        }
    }

    var gradient: LinearGradient {
        switch self {
        case .hot:
            return LinearGradient(colors: [Color(hex: 0xff4500), Color(hex: 0xff6b35)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .crown:
            return LinearGradient(colors: [VeloraPalette.orange, Color(hex: 0xea580c)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .nightOwl:
            return LinearGradient(colors: [Color(hex: 0x7c3aed), Color(hex: 0x4c1d95)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .exclusive:
            return LinearGradient(colors: [VeloraPalette.cyan, Color(hex: 0x0891b2)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .staffPick:
            return LinearGradient(colors: [Color(hex: 0xfbbf24), Color(hex: 0xf59e0b)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    static let staffPickIDs: Set<String> = ["aria"]
    static let exclusiveIDs: Set<String> = ["seraphine"]
    static let hotIDs: Set<String> = ["aria", "seraphine"]
}

private struct BadgeChip: View {
    let badge: CompanionBadge
    let style: BadgeStyle

    enum BadgeStyle {
        case compact
        case full
    }

    var body: some View {
        switch style {
        case .compact:
            Image(systemName: badge.icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(badge.gradient, in: Circle())
        case .full:
            HStack(spacing: 5) {
                Image(systemName: badge.icon).font(.system(size: 10))
                Text(badge.label).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(badge.color)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(badge.color.opacity(0.20), in: Capsule())
            .overlay(Capsule().stroke(badge.color.opacity(0.40)))
        }
    }
}

struct HomeChattedItem: Identifiable {
    let companion: CompanionProfile
    let subtitle: String
    let unread: Bool
    var id: String { companion.id }
}

/// "聊过的人" row under the flagship carousel on the Today home:
/// round avatars with a purple glass rim, a pink dot when she left a
/// note, name + her note / last state underneath. Hidden entirely
/// when there is nobody chatted with yet.
private struct ChattedPeopleRow: View {
    let items: [HomeChattedItem]
    let onSelect: (CompanionProfile) -> Void
    let onAll: () -> Void

    private var zh: Bool { Locale.current.language.languageCode?.identifier == "zh" }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(zh ? "聊过的人" : "People you've talked with")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button(action: onAll) {
                        Text(zh ? "全部 ›" : "All ›")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 18) {
                        ForEach(items.prefix(12)) { item in
                            Button { onSelect(item.companion) } label: {
                                VStack(spacing: 7) {
                                    CompanionImage(companion: item.companion)
                                        .frame(width: 66, height: 66)
                                        .clipShape(Circle())
                                        .overlay(Circle().stroke(Color(red: 0.84, green: 0.75, blue: 1.0).opacity(0.85), lineWidth: 2))
                                        .overlay(alignment: .topTrailing) {
                                            if item.unread {
                                                Circle()
                                                    .fill(Color(red: 0.96, green: 0.35, blue: 0.55))
                                                    .frame(width: 14, height: 14)
                                                    .overlay(Circle().stroke(Color(red: 0.06, green: 0.04, blue: 0.08), lineWidth: 2.5))
                                                    .offset(x: 1, y: 1)
                                            }
                                        }
                                    Text(item.companion.displayName)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(item.subtitle)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                                .frame(width: 86)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct RootTabBar: View {
    let active: VeloraTab
    let unreadCount: Int
    let onChange: (VeloraTab) -> Void
    @State private var keyboardVisible = false

    var body: some View {
        VStack {
            Spacer()
            VeloraTabBar(active: active, unreadCount: unreadCount, onChange: onChange)
                .opacity(keyboardVisible ? 0 : 1)
                .allowsHitTesting(!keyboardVisible)
                .accessibilityHidden(keyboardVisible)
        }
        .ignoresSafeArea(edges: .bottom)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
    }
}

/// A tab screen that stays mounted after its first visit. While hidden
/// it compares equal to itself, so SwiftUI skips re-evaluating its body
/// when the root view refreshes for another tab — switching tabs flips
/// visibility instead of rebuilding the destination (and re-running its
/// layout, image tasks and on-appear work) on the tap frame.
private struct RetainedTabScreen<Content: View>: View, Equatable {
    let isVisible: Bool
    @ViewBuilder let content: () -> Content

    nonisolated static func == (lhs: RetainedTabScreen, rhs: RetainedTabScreen) -> Bool {
        !lhs.isVisible && !rhs.isVisible
    }

    var body: some View {
        content()
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

private struct VeloraTabBar: View {
    let active: VeloraTab
    let unreadCount: Int
    let onChange: (VeloraTab) -> Void

    var body: some View {
        // UITabBar owns its glass, insets, selection and badge. No enclosing material.
        NativeVeloraTabBar(active: active, unreadCount: unreadCount, onChange: onChange)
            .frame(maxWidth: .infinity)
            .frame(height: 83)
    }
}

/// A standalone system tab bar keeps the existing screen router in charge.
/// The delegate also forwards taps on the active tab, including Chats reselect.
private struct NativeVeloraTabBar: UIViewRepresentable {
    let active: VeloraTab
    let unreadCount: Int
    let onChange: (VeloraTab) -> Void

    func makeUIView(context: Context) -> UITabBar {
        let tabBar = UITabBar()
        tabBar.itemPositioning = .fill
        tabBar.tintColor = UIColor(VeloraRedesign.rose)
        tabBar.unselectedItemTintColor = UIColor(VeloraRedesign.textSecondary)
        tabBar.delegate = context.coordinator
        tabBar.items = VeloraTab.visible.enumerated().map { index, tab in
            UITabBarItem(title: tab.label, image: UIImage(systemName: tab.systemImage), tag: index)
        }
        return tabBar
    }

    func updateUIView(_ tabBar: UITabBar, context: Context) {
        context.coordinator.onChange = onChange
        let selected = VeloraTab.visible.contains(active) ? active : .discover
        for (item, tab) in zip(tabBar.items ?? [], VeloraTab.visible) {
            if tab == selected && tabBar.selectedItem !== item { tabBar.selectedItem = item }
            if tab == .chatlist {
                let badge = unreadCount == 0 ? nil : unreadCount > 99 ? "99+" : "\(unreadCount)"
                if item.badgeValue != badge {
                    item.badgeValue = badge
                    item.badgeColor = UIColor(VeloraRedesign.rose)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    final class Coordinator: NSObject, UITabBarDelegate {
        var onChange: (VeloraTab) -> Void

        init(onChange: @escaping (VeloraTab) -> Void) { self.onChange = onChange }

        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
            guard VeloraTab.visible.indices.contains(item.tag) else { return }
            onChange(VeloraTab.visible[item.tag])
        }
    }
}

private struct MessageCircleTabIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 24
        let offsetX = rect.midX - side / 2
        let offsetY = rect.midY - side / 2
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: offsetX + x * scale, y: offsetY + y * scale)
        }

        var path = Path()
        path.addEllipse(in: CGRect(
            x: offsetX + 3.5 * scale,
            y: offsetY + 3.5 * scale,
            width: 17 * scale,
            height: 17 * scale
        ))
        path.move(to: point(8.4, 18.3))
        path.addLine(to: point(4.2, 20.0))
        path.addLine(to: point(5.7, 15.8))
        return path
    }
}

private struct GlassPanel<Content: View>: View {
    let radius: CGFloat
    let content: Content

    init(radius: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.content = content()
    }

    var body: some View {
        content
            .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(VeloraRedesign.border))
    }
}

private struct PrimaryButton<Content: View>: View {
    let action: () -> Void
    let content: Content

    init(action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            content
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VeloraRedesign.ctaText)
                .frame(maxWidth: .infinity)
                .legacyButtonDecoration { $0.background(VeloraPalette.primaryGradient, in: Capsule()) }
        }
        .nativeProminentGlassButton(tint: VeloraRedesign.rose, legacy: PlainButtonStyle())
    }
}

private struct GhostButton<Content: View>: View {
    let action: () -> Void
    let content: Content

    init(action: @escaping () -> Void = {}, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            content
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.70))
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.45), in: Capsule())
                .overlay(Capsule().stroke(VeloraRedesign.border))
        }
        .buttonStyle(.plain)
    }
}

/// Keychain-backed "welcome popup already shown" flag. UserDefaults would be
/// wiped by an uninstall, re-showing the popup on every reinstall even though
/// the gift itself (Keychain-persisted) is not re-granted.
private enum WelcomeGiftAnnouncement {
    private static let service = "black.velora.app.iap"
    private static let account = "welcome_gift_announced_v1"

    static var wasShown: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func markShown() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        var add = query
        add[kSecValueData as String] = Data([1])
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: Data([1])] as CFDictionary)
        }
    }
}

/// One-time welcome sheet announcing the new-user gift: 7-day Pro trial +
/// 30 Energy. Shown over a dimmed backdrop on first launch while the trial
/// is active, so users know Pro is a gift (with an end date) rather than
/// assuming it's the baseline experience.
private struct WelcomeGiftCard: View {
    let trialExpiresAt: Date?
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.60).ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "gift.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .background(VeloraPalette.premiumGradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: VeloraPalette.primary.opacity(0.40), radius: 24)

                VStack(spacing: 6) {
                    Text("A gift for you")
                        .font(.system(size: 22, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                    Text("Welcome to Velora — enjoy these on us")
                        .font(.system(size: 13))
                        .foregroundStyle(VeloraPalette.muted)
                }

                VStack(spacing: 12) {
                    giftRow(icon: "crown.fill", tint: VeloraPalette.primary,
                            title: "7-day Pro trial",
                            detail: "Everything unlocked — unlimited chat, voice, images & memory")
                    giftRow(icon: "bolt.fill", tint: VeloraPalette.cyan,
                            title: "30 Energy",
                            detail: "Spend on photos & gifts")
                }

                if let trialExpiresAt {
                    Text("Trial ends \(trialExpiresAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                }

                PrimaryButton(action: onDismiss) {
                    Text("Start exploring")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(height: 50)
                }
            }
            .padding(24)
            .frame(maxWidth: 340)
            .background(VeloraPalette.popover, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.white.opacity(0.10)))
            .padding(.horizontal, 24)
        }
    }

    private func giftRow(icon: String, tint: Color, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The app-wide subscription entry: a crown + "PRO" gradient capsule.
/// Used on the home header and the Me page so the upgrade entry looks the
/// same everywhere. Callers should hide it for already-subscribed users.
private struct ProEntryButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "star.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("Upgrade")
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .legacyButtonDecoration { label in
                label.background(VeloraPalette.premiumGradient, in: Capsule())
                    .shadow(color: VeloraPalette.primary.opacity(0.30), radius: 8)
            }
        }
        .nativeProminentGlassButton(tint: VeloraPalette.primary, legacy: PlainButtonStyle())
    }
}

/// Shown in place of `ProEntryButton` once the user actually pays. Free and
/// trial users keep seeing the upgrade call-to-action; a paying subscriber has
/// nothing left to buy, so the slot becomes a status badge instead of going
/// blank (owner request 2026-07-26).
private struct ProCrownBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "crown.fill")
                .font(.system(size: 11, weight: .bold))
            Text("Pro")
                .font(.system(size: 12, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(VeloraPalette.premiumGradient, in: Capsule())
        .shadow(color: VeloraPalette.primary.opacity(0.30), radius: 8)
        .accessibilityLabel("Pro subscriber")
    }
}

private struct IconCircle: View {
    let systemImage: String
    var tint: Color = .white.opacity(0.85)
    var size: CGFloat = 36
    var background: Color = Color.black.opacity(0.50)

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(background, in: Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.10)))
    }
}

private enum PublicAvatarResolution: Equatable {
    case thumbnail
    case portrait
}

private struct CatalogAvatarFile: Sendable {
    let url: URL?
}

private enum CatalogAvatarFilesKey: EnvironmentKey {
    static let defaultValue: [String: CatalogAvatarFile] = [:]
}

private extension EnvironmentValues {
    var catalogAvatarFiles: [String: CatalogAvatarFile] {
        get { self[CatalogAvatarFilesKey.self] }
        set { self[CatalogAvatarFilesKey.self] = newValue }
    }
}

private struct CompanionImage: View {
    @Environment(\.catalogAvatarFiles) private var catalogAvatarFiles
    let companion: CompanionProfile
    var publicAvatarResolution: PublicAvatarResolution? = nil

    /// Only use a seed when its exact official identity matches. This covers
    /// the first download and cold disk decode without replacing a UGC face.
    static func seedAsset(for companion: CompanionProfile) -> String? {
        guard companion.isOfficial, !companion.isUserCreated,
              ["aria", "dorian", "sua", "vivienne"].contains(companion.id) else { return nil }
        return "velora_\(companion.id)"
    }

    /// Names that mean "no real avatar". "avatar_placeholder" is the legacy
    /// bundled photo deleted on owner order 2026-07-18 — a stranger's face
    /// leaked onto every avatarless character (and being landscape it blew up
    /// layouts); the name is still intercepted so old saved data renders the
    /// neutral placeholder instead of a missing-asset blank.
    static let placeholderNames: Set<String> = ["sample_portrait", "avatar_placeholder"]

    var body: some View {
        if let cached = catalogAvatarFiles[companion.id] {
            let seedAsset = Self.seedAsset(for: companion)
            if let url = cached.url {
                CachedPublicAvatar(url: url, resolution: publicAvatarResolution ?? .portrait, seedAsset: seedAsset)
            } else if let seedAsset {
                Image(seedAsset).resizable().scaledToFill()
            } else {
                NeutralAvatarPlaceholder()
            }
        } else {
            legacyAvatar
        }
    }

    @ViewBuilder
    private var legacyAvatar: some View {
        switch companion.avatarSource {
        case .bundledAsset(let name):
            bundled(name)
        case .localImage(let fileName):
            if let image = UIImage(data: (try? Data(contentsOf: CompanionAvatarStore().fileURL(for: fileName))) ?? Data()) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                bundled(companion.imageName)
            }
        case .generatedImage(let urlString, _):
            if urlString.hasPrefix("mock://velora/avatar/") {
                MockAvatarPreview(urlString: urlString)
            } else if let url = URL(string: urlString) {
                if let publicAvatarResolution, companion.isPubliclyVisible, url.scheme == "https" {
                    CachedPublicAvatar(url: url, resolution: publicAvatarResolution)
                } else {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image): image.resizable().scaledToFill()
                        default: bundled(companion.imageName)
                        }
                    }
                }
            } else {
                bundled(companion.imageName)
            }
        }
    }

    @ViewBuilder
    private func bundled(_ name: String) -> some View {
        if Self.placeholderNames.contains(name) {
            NeutralAvatarPlaceholder()
        } else {
            Image(name).resizable().scaledToFill()
        }
    }
}

/// Design portraits are scoped to the redesigned screens. Uploaded and
/// generated avatars still use the production avatar source.
private struct VeloraEditorialPortrait: View {
    @Environment(\.catalogAvatarFiles) private var catalogAvatarFiles
    let companion: CompanionProfile
    let size: CGSize
    var verticalCrop: CGFloat = 0.5
    var publicAvatarResolution: PublicAvatarResolution? = nil

    private var designImage: UIImage? {
        guard catalogAvatarFiles[companion.id] == nil,
              companion.isOfficial, case .bundledAsset(let name) = companion.avatarSource else {
            return nil
        }
        return UIImage(named: "redesign_\(name)")
    }

    var body: some View {
        Group {
            if let image = designImage, image.size.width > 0, image.size.height > 0 {
                let scale = max(size.width / image.size.width, size.height / image.size.height)
                let width = image.size.width * scale
                let height = image.size.height * scale
                Image(uiImage: image)
                    .resizable()
                    .frame(width: width, height: height)
                    .offset(y: (height - size.height) * (0.5 - verticalCrop))
                    .frame(width: size.width, height: size.height)
            } else {
                CompanionImage(companion: companion, publicAvatarResolution: publicAvatarResolution
                               ?? (max(size.width, size.height) <= 120 ? .thumbnail : .portrait))
                    .frame(width: size.width, height: size.height, alignment: verticalCrop == 0.5 ? .center : .top)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

private struct CachedPublicAvatar: View {
    let url: URL
    let resolution: PublicAvatarResolution
    var seedAsset: String? = nil
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        let cache = PublicAvatarImageCache.shared
        let portrait = resolution == .portrait ? cache.cachedPortrait(url) : nil
        let image = portrait ?? (loaded?.url == url ? loaded?.image : cache.cached(url))
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if let seedAsset {
                Image(seedAsset).resizable().scaledToFill()
            } else {
                NeutralAvatarPlaceholder()
            }
        }
        .task(id: url) { @MainActor in
            if resolution == .portrait, url.isFileURL {
                // Catalog originals are already on disk. Decode just the requested size.
                if let image = await cache.portrait(for: url), !Task.isCancelled { loaded = (url, image) }
                return
            }
            guard let image = await cache.image(for: url), !Task.isCancelled else { return }
            loaded = (url, image)
            if resolution == .portrait, let portrait = await cache.portrait(for: url), !Task.isCancelled {
                loaded = (url, portrait)
            }
        }
    }
}

/// Cards and detail portraits share each public avatar's downloaded bytes.
@MainActor
final class PublicAvatarImageCache {
    static let shared = PublicAvatarImageCache()
    private let thumbnails = NSCache<NSURL, UIImage>()
    private let portraits = NSCache<NSURL, UIImage>()
    private let files = PublicAvatarFiles()
    private var inFlight: [URL: Task<Void, Never>] = [:]
    private var portraitLoads: [URL: Task<Void, Never>] = [:]

    private init() {
        thumbnails.totalCostLimit = 96 * 1024 * 1024
        portraits.totalCostLimit = 32 * 1024 * 1024
    }

    func cached(_ url: URL) -> UIImage? {
        thumbnails.object(forKey: url as NSURL)
    }

    func cachedPortrait(_ url: URL) -> UIImage? {
        portraits.object(forKey: url as NSURL)
    }

    func discardLegacyFiles() async {
        thumbnails.removeAllObjects()
        portraits.removeAllObjects()
        await files.discardLegacyFiles()
    }

    func image(for url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        if let existing = inFlight[url] {
            await existing.value
            return cached(url)
        }

        let load = Task { @MainActor in
            defer { inFlight[url] = nil }
            guard let thumbnail = await files.thumbnail(url) else { return }
            thumbnails.setObject(UIImage(cgImage: thumbnail), forKey: url as NSURL,
                                 cost: thumbnail.bytesPerRow * thumbnail.height)
        }
        inFlight[url] = load
        await load.value
        return cached(url)
    }

    func portrait(for url: URL) async -> UIImage? {
        if let portrait = cachedPortrait(url) { return portrait }
        if let existing = portraitLoads[url] {
            await existing.value
            return cachedPortrait(url)
        }

        // A tap can replace the card while it prepares the portrait. Keep that work in the cache.
        let load = Task(priority: .utility) { @MainActor in
            defer { portraitLoads[url] = nil }
            // The thumbnail may already be in memory while its original bytes are being saved.
            if let existing = inFlight[url] { await existing.value }
            guard let portrait = await files.readPortrait(url) else { return }
            portraits.setObject(UIImage(cgImage: portrait), forKey: url as NSURL,
                                cost: portrait.bytesPerRow * portrait.height)
        }
        portraitLoads[url] = load
        await load.value
        return cachedPortrait(url)
    }
}

private actor PublicAvatarFiles {
    static let maxImageBytes = 8 * 1024 * 1024
    private let diskLimit = 96 * 1024 * 1024
    private let directory = URL.cachesDirectory.appendingPathComponent("velora-public-avatars", isDirectory: true)
    private var storesLegacyFiles = true

    static func decode(_ data: Data, maxPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // Keep ImageIO and disk I/O off the main actor, including legacy URLs.
    func thumbnail(_ url: URL) async -> CGImage? {
        if let data = read(url), let thumbnail = Self.decode(data, maxPixels: 512) { return thumbnail }
        guard !url.isFileURL, let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= Self.maxImageBytes,
              CompanionCatalogClient.acceptsImage(data, mimeType: response.mimeType),
              let thumbnail = Self.decode(data, maxPixels: 512) else { return nil }
        write(data, for: url)
        return thumbnail
    }

    func readPortrait(_ url: URL) async -> CGImage? {
        if let data = read(url), let portrait = Self.decode(data, maxPixels: 1_600) {
            return portrait
        }
        // No disk copy (legacy files discarded): download the original and
        // decode at portrait size directly. Returning nil here left callers
        // with the 512px thumbnail stretched over full cards — the blurred
        // story-space pictures (owner 2026-12-25).
        guard !url.isFileURL, let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= Self.maxImageBytes,
              CompanionCatalogClient.acceptsImage(data, mimeType: response.mimeType),
              let portrait = Self.decode(data, maxPixels: 1_600) else { return nil }
        write(data, for: url)
        return portrait
    }

    func read(_ url: URL) -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url, options: .mappedIfSafe) }
        guard storesLegacyFiles else { return nil }
        let file = fileURL(for: url)
        guard let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func write(_ data: Data, for url: URL) {
        guard storesLegacyFiles else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(for: url), options: .atomic)
            trim()
        } catch {
            // The avatar can still be served from memory for this session.
        }
    }

    func discardLegacyFiles() {
        storesLegacyFiles = false
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let filename = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(filename)
    }

    private func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        )) ?? []
        let files = urls.compactMap { url -> (url: URL, bytes: Int, modified: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), let bytes = values.fileSize else { return nil }
            return (url, bytes, values.contentModificationDate ?? .distantPast)
        }
        var bytes = files.reduce(0) { $0 + $1.bytes }
        for file in files.sorted(by: { $0.modified < $1.modified }) where bytes > diskLimit {
            if (try? FileManager.default.removeItem(at: file.url)) != nil { bytes -= file.bytes }
        }
    }
}

/// Flat, brand-neutral stand-in for characters without an avatar: gray field
/// with a soft person silhouette. Expands to whatever frame the call site
/// sets, so it can never distort a layout the way an intrinsic-sized photo can.
private struct NeutralAvatarPlaceholder: View {
    var body: some View {
        ZStack {
            Color(hex: 0x2a2a2e)
            Image(systemName: "person.fill")
                .resizable()
                .scaledToFit()
                .scaleEffect(0.45)
                .foregroundStyle(Color.white.opacity(0.16))
        }
    }
}

private struct MockAvatarPreview: View {
    let urlString: String

    private var palette: [Color] {
        let hash = abs(urlString.hashValue)
        let palettes: [[Color]] = [
            [Color(hex: 0xead7c8), Color(hex: 0x724e68), Color(hex: 0x121018)],
            [Color(hex: 0xf1d8ea), Color(hex: 0x7353ba), Color(hex: 0x151019)],
            [Color(hex: 0xd6eef8), Color(hex: 0x386fa4), Color(hex: 0x101820)],
            [Color(hex: 0xf3e2c7), Color(hex: 0x9a6d38), Color(hex: 0x17120f)]
        ]
        return palettes[hash % palettes.count]
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: palette,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 10) {
                Circle()
                    .fill(Color.white.opacity(0.34))
                    .frame(width: 52, height: 52)
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(Color.white.opacity(0.26))
                            .frame(width: 84, height: 48)
                            .offset(y: 42)
                    }
                Text("AI")
                    .font(.system(size: 18, weight: .black))
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.top, 24)
            }
        }
        .clipped()
    }
}

/// Shows a real generated avatar candidate. Mock candidates use `mock://` URLs that
/// can't be loaded, so they fall back to the placeholder; real candidates carry a
/// `data:` URL from the Gateway and are decoded/rendered via AsyncImage.
private struct AvatarCandidatePreview: View {
    let urlString: String

    var body: some View {
        if urlString.hasPrefix("mock://") {
            MockAvatarPreview(urlString: urlString)
        } else if let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                case .failure:
                    MockAvatarPreview(urlString: urlString)
                default:
                    ZStack {
                        Color.white.opacity(0.08)
                        ProgressView().tint(.white)
                    }
                }
            }
        } else {
            MockAvatarPreview(urlString: urlString)
        }
    }
}

/// Pinch-to-zoom + drag-to-pan wrapper for the fullscreen avatar viewer, matching
/// the Photos app convention. Double-tap toggles between fit and a fixed zoom level.
private struct ZoomableAvatarImage<Content: View>: View {
    @ViewBuilder let content: Content

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let minScale: CGFloat = 1
    private let maxScale: CGFloat = 5
    private let doubleTapScale: CGFloat = 2.5

    var body: some View {
        content
            .scaleEffect(scale)
            .offset(offset)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value, minScale), maxScale)
                    }
                    .onEnded { _ in
                        lastScale = scale
                        if scale <= minScale {
                            resetZoom()
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        guard scale > minScale else { return }
                        offset = CGSize(
                            width: lastOffset.width + value.translation.width,
                            height: lastOffset.height + value.translation.height
                        )
                    }
                    .onEnded { _ in
                        lastOffset = offset
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    if scale > minScale {
                        resetZoom()
                    } else {
                        scale = doubleTapScale
                        lastScale = doubleTapScale
                    }
                }
            }
    }

    private func resetZoom() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
            scale = minScale
            lastScale = minScale
            offset = .zero
            lastOffset = .zero
        }
    }
}

private struct DiscoverScreen: View {
    let runtime: VeloraRuntimeState
    let companions: [CompanionProfile]
    let isLoadingCatalog: Bool
    let serverCards: [DiscoverCardEntry]?
    let serverRotation: DiscoverFeedRotation?
    let companionStats: [String: CompanionStat]
    let publicCompanionsByID: [String: PublicCompanionDTO]
    /// Hide the PRO entry only for actual Pro subscribers — free users AND
    /// trial/legacy-plus users all still see the upsell.
    let isPro: Bool
    let energyBalance: Int
    let serverSlots: [String: DiscoverFeedItem.Slot]
    let isSaved: (CompanionProfile) -> Bool
    let onToggleSaved: (CompanionProfile) -> Void
    let isVisible: Bool
    let trackVisibility: Bool
    let nextPublicCursor: String?
    let publicPagingFailed: Bool
    let refreshPublicFeed: @MainActor () async -> Void
    let loadPublicPage: @MainActor (String) async -> Void
    let onNavigate: (VeloraScreen) -> Void
    let onSelect: (DiscoverCardEntry, VeloraScreen) -> Void
    let onVisibleCards: (Set<DiscoverAttribution>) -> Void
    let onDeleteCompanion: ((CompanionProfile) -> Void)?
    /// Today home only: chatted-people row under the flagship carousel.
    let isTodayHome: Bool
    let chattedItems: [HomeChattedItem]
    let onSelectChatted: (CompanionProfile) -> Void
    let onAllChatted: () -> Void
    @State private var filters = CompanionDiscoverFilter()
    @State private var searchText = ""
    /// The redesign search field is hidden until the top-bar search button
    /// opens it; typing then filters live (submittedQuery stays in sync).
    @State private var isSearchExpanded = false
    /// Live query: kept in sync from the search field on every keystroke
    /// (redesign 2026-12-10 — typing filters immediately, the old
    /// submit-only behaviour is gone).
    @State private var submittedQuery = ""
    @State private var searchDebounceTask: Task<Void, Never>?

    private var isFiltering: Bool {
        filters.isActive || !submittedQuery.isEmpty
    }

    private var catalogSkeleton: some View {
        VStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 24).fill(VeloraRedesign.card).frame(height: 240)
            ForEach(0..<3) { _ in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 18).fill(VeloraRedesign.card).frame(height: 132)
                    RoundedRectangle(cornerRadius: 18).fill(VeloraRedesign.card).frame(height: 132)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading companions"))
    }

    private var visibleCards: [DiscoverCardEntry] {
        var cards = feedCards
        if let serverCards, !submittedQuery.isEmpty {
            let feedCardIDs = Set(serverCards.map(\.id))
            let fromCatalog = companions.filter { profile in
                guard !feedCardIDs.contains(profile.id) else { return false }
                return profile.isOfficial || !profile.id.hasPrefix("pub-")
            }
            cards += fromCatalog.map { DiscoverCardEntry(profile: $0) }
        }
        return cards.filter { card in
            matchesSearch(card.profile) && filters.matches(
                card.profile, isNew: slot(of: card) == .new, publishedPrompt: publishedPrompt(for: card.profile)
            )
        }
    }

    private func publishedPrompt(for profile: CompanionProfile) -> String? {
        guard profile.isUserCreated, case let .published(_, id, _) = profile.publishState else { return nil }
        return publicCompanionsByID[id]?.promptProfile
    }

    /// Feed order before any category/search filtering — the hero and the
    /// showcase are drawn from the server ranking itself, never from the
    /// paged grid below.
    private var feedCards: [DiscoverCardEntry] {
        serverCards ?? companions.map { DiscoverCardEntry(profile: $0) }
    }

    /// The server uses the publication ID for a public profile.
    private func slot(of card: DiscoverCardEntry) -> DiscoverFeedItem.Slot? {
        if let slot = serverSlots[card.attribution?.companionID ?? card.id] { return slot }
        if card.reason == .curated { return .curated }
        if card.reason == .newlyPublished { return .new }
        if card.reason == .recentActivity { return .hot }
        if card.profile.companionBadges.contains(.hot) { return .hot }
        if card.profile.companionBadges.contains(.staffPick) { return .curated }
        return nil
    }

    private func card(withServerID id: String) -> DiscoverCardEntry? {
        serverCards?.first { $0.attribution?.companionID == id }
    }

    // Only canonical flagship profiles from the visible catalog, never a
    // similarly named UGC profile or an unrelated rotating recommendation.
    @Environment(\.catalogAvatarFiles) private var avatarFiles

    private var flagshipCards: [DiscoverCardEntry] {
        [FlagshipRole.vivienne, .sua, .odette].compactMap { role -> DiscoverCardEntry? in
            guard let profile = companions.first(where: { $0.flagship == role }) else { return nil }
            // Never drop a flagship card while her catalog avatar file is
            // still downloading: Vivienne/Sua survive on bundled seed art,
            // Odette (UGC, no seed) was silently removed from the carousel
            // until her file landed. CompanionImage falls back to the
            // remote avatar URL meanwhile.
            return serverCards?.first { $0.id == profile.id } ?? DiscoverCardEntry(profile: profile)
        }
    }

    /// Preserve the previous hero reservation for the lower feed's ranking and deduplication only.
    /// Older feeds and offline catalogs use the daily rotation of the first five cards.
    private var featuredCard: DiscoverCardEntry? {
        if let serverRotation {
            guard let id = serverRotation.featuredID else { return nil }
            return card(withServerID: id)
        }
        guard !feedCards.isEmpty else { return nil }
        let pool = Array(feedCards.prefix(5))
        let dayNumber = Int(Date().timeIntervalSince1970 / 86400)
        return pool[dayNumber % pool.count]
    }

    /// Server rotation keeps its assigned order; older feeds fill the
    /// showcase from available hot, new, and ranked cards. Either way the
    /// showcase shows 4 cards whenever the feed has enough — a rotation id
    /// that resolves to no card (e.g. an official character the local
    /// archive lookup dropped) is backfilled from the front of the feed,
    /// never rendered as an empty slot. Backfilled cards are pinned out
    /// of the grid below via `gridCards`, like assigned picks.
    private var showcaseCards: [DiscoverCardEntry] {
        let heroID = featuredCard?.id
        if let serverRotation {
            var seenProfileIDs = Set([heroID].compactMap { $0 })
            var picks: [DiscoverCardEntry] = []
            var unresolvedIDs: [String] = []
            for id in serverRotation.showcaseIDs {
                guard let card = card(withServerID: id) else {
                    unresolvedIDs.append(id)
                    continue
                }
                guard seenProfileIDs.insert(card.id).inserted else { continue }
                picks.append(card)
            }
            #if DEBUG
            if !unresolvedIDs.isEmpty {
                print("[Discover] Unresolved showcase ids: \(unresolvedIDs.joined(separator: ", "))")
            }
            #endif
            if picks.count < 4 {
                for card in feedCards where picks.count < 4 {
                    guard seenProfileIDs.insert(card.id).inserted else { continue }
                    picks.append(card)
                }
            }
            return picks
        }
        let pool = feedCards.filter { $0.id != heroID }
        let hot = pool.filter { slot(of: $0) == .hot }.prefix(2)
        let new = pool.filter { slot(of: $0) == .new }.prefix(2)
        var picks = Array(hot) + Array(new)
        if picks.count < 4 {
            let picked = Set(picks.map(\.id))
            let fill = pool.filter { !picked.contains($0.id) && slot(of: $0) != .curated }
                .prefix(4 - picks.count)
            picks += fill
        }
        return Array(picks.prefix(4))
    }

    private func showcaseBadge(for card: DiscoverCardEntry) -> CompanionGridCard.ShowcaseBadge? {
        switch slot(of: card) {
        case .hot: return .hot
        case .new: return .new
        case .curated: return .curated
        case .ranked, nil: return nil
        }
    }

    /// Skip cards already shown as the hero or in the showcase.
    private func gridCards(showcase: [DiscoverCardEntry]) -> [DiscoverCardEntry] {
        let pinned = Set([featuredCard?.id].compactMap { $0 } + showcase.map(\.id))
        return feedCards.filter { !pinned.contains($0.id) }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                stickyHeader
                // Search field only after the top-bar search button opens it
                // (redesign 2026-12-10) — no persistent search box. It stays
                // mounted but collapsed, so opening it does not pay
                // UISearchBar creation + first-responder setup on the tap
                // frame that also raises the keyboard.
                searchBar
                    .frame(height: isSearchExpanded ? 44 : 0)
                    .opacity(isSearchExpanded ? 1 : 0)
                    .allowsHitTesting(isSearchExpanded)
                    .accessibilityHidden(!isSearchExpanded)
                    .clipped()
                    .padding(.horizontal, 16)
                    .padding(.bottom, isSearchExpanded ? 12 : 0)
                if isLoadingCatalog {
                    catalogSkeleton
                        .padding(.horizontal, 18)
                } else if isFiltering {
                    filteredResults
                } else {
                    // Computed once: these groups used to be re-derived
                    // several times per body pass (showcase alone three
                    // times), which is exactly the frame that also has to
                    // insert the search bar and raise the keyboard.
                    let lineup = flagshipCards
                    let showcase = showcaseCards
                    let grid = gridCards(showcase: showcase)
                    if isTodayHome, !lineup.isEmpty {
                        FlagshipStoryCarousel(runtime: runtime, cards: lineup, active: trackVisibility && !isSearchExpanded,
                                              onChat: { onSelect($0, .chatconvo) },
                                              isSaved: isSaved, onToggleSaved: onToggleSaved)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 18)
                    }
                    if isTodayHome, !chattedItems.isEmpty {
                        ChattedPeopleRow(items: chattedItems, onSelect: onSelectChatted, onAll: onAllChatted)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 20)
                    }
                    filtersBar
                        .padding(.bottom, 12)
                    if !showcase.isEmpty {
                        showcaseSection(showcase)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 20)
                    }
                    sectionHeading("All companions")
                        .padding(.horizontal, 18)
                        .padding(.bottom, 12)
                    if grid.isEmpty && nextPublicCursor == nil {
                        emptySearchState
                            .padding(.horizontal, 16)
                    } else {
                        cardsGrid(grid)
                            .padding(.horizontal, 18)
                    }
                }
                if let nextPublicCursor {
                    PublicFeedAutoLoader(cursor: nextPublicCursor, failed: publicPagingFailed, load: loadPublicPage)
                }
            }
            .padding(.bottom, 120)
            // One delete alert for every grid on this screen (hero,
            // showcase, search results, all-companions) — the grids share
            // the same companionToDelete state.
            .alert("Delete Companion", isPresented: $showDeleteAlert) {
                Button("Cancel", role: .cancel) { companionToDelete = nil }
                Button("Delete", role: .destructive) {
                    if let c = companionToDelete { onDeleteCompanion?(c) }
                    companionToDelete = nil
                }
            } message: {
                Text(companionToDelete?.isUserCreated == true
                    ? "Are you sure you want to delete \(companionToDelete?.name ?? "this companion")? This cannot be undone."
                    : "This removes \(companionToDelete?.name ?? "this companion") from your app. Other users are not affected.")
            }
        }
        .overlayPreferenceValue(DiscoverVisibilityKey.self) { anchors in
            GeometryReader { geometry in
                // The tab bar and raised Create button overlay the scroll view.
                // Viewport excludes the floating bar's footprint: 50pt row +
                // 10pt bottom gap + 18pt raised Create circle = 78pt.
                let viewport = CGRect(
                    x: 0, y: 0, width: geometry.size.width, height: max(0, geometry.size.height - 78)
                )
                let visible = Set(anchors.compactMap { attribution, anchor -> DiscoverAttribution? in
                    guard trackVisibility, !showDeleteAlert else { return nil }
                    let card = geometry[anchor]
                    let covered = card.intersection(viewport)
                    guard !covered.isNull, card.height > 0, covered.height >= card.height / 2 else { return nil }
                    return attribution
                })
                Color.clear.onChange(of: visible, initial: true) { _, current in
                    onVisibleCards(current)
                }
            }
            .allowsHitTesting(false)
        }
        .refreshable { await refreshPublicFeed() }
        .onChange(of: serverCards != nil) { _, hasServerFeed in
            if !hasServerFeed && filters.category == .new { filters.category = .all }
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        // Bottom fade (fix 2026-12-10 #4): cards sliding under the
        // floating tab bar fade out instead of being hard-sliced.
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [VeloraRedesign.background, VeloraRedesign.background.opacity(0.0)],
                startPoint: .bottom, endPoint: .top
            )
            .frame(height: 116)
            .allowsHitTesting(false)
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardOnTap()
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Redesign top bar (2026-12-10): brand + tagline left, smart
    /// energy/upgrade pill and search button. No bell, no
    /// persistent search box.
    private var stickyHeader: some View {
        HStack(alignment: .bottom, spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                Text("VELORA")
                    .font(VeloraRedesign.display(25, .semibold))
                    .tracking(7.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(VeloraRedesign.text)
                Text("She's been waiting for you.")
                    .font(VeloraRedesign.sans(11.5, .medium))
                    .tracking(0.55)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(VeloraRedesign.textSecondary)
            }
            Spacer()
            VeloraEnergyPill(isPro: isPro, balance: energyBalance, onNavigate: onNavigate)
                .fixedSize(horizontal: true, vertical: false)
            if !isSearchExpanded { searchButton }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
    }

    // Once open, UISearchBar owns the only cancel button.
    private var searchButton: some View {
        Button {
            isSearchExpanded = true
        } label: {
            VeloraHeaderIcon(symbol: "magnifyingglass")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search companions")
    }

    private var searchBar: some View {
        VeloraNativeSearchBar(
            text: $searchText,
            placeholder: String(localized: "Search companions"),
            tint: VeloraRedesign.rose,
            isVisible: isVisible && isSearchExpanded,
            focusOnMount: isSearchExpanded,
            onSubmit: { submittedQuery = trimmedQuery },
            onCancel: closeSearch
        )
        .onChange(of: searchText) { _, _ in
            // Live filtering, debounced a beat: re-filtering the whole
            // catalog on every keystroke frame is what made typing feel
            // heavy; 120ms is below perception for search results.
            searchDebounceTask?.cancel()
            let query = trimmedQuery
            searchDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                submittedQuery = query
            }
        }
    }

    private func closeSearch() {
        searchDebounceTask?.cancel()
        searchText = ""
        submittedQuery = ""
        isSearchExpanded = false
    }

    private var filtersBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(.all)
                visualStyleMenu
                ageRangeMenu
                ForEach(CompanionDiscoverFilter.Category.allCases.filter {
                    $0 != .all && ($0 != .new || serverCards != nil)
                }, id: \.self) { category in
                    categoryChip(category)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func categoryChip(_ category: CompanionDiscoverFilter.Category) -> some View {
        let selected = category == .all ? !filters.isActive : filters.category == category
        return Button {
            if category == .all {
                filters = CompanionDiscoverFilter()
            } else {
                filters.category = category
            }
        } label: {
            filterChip(Text(LocalizedStringKey(category.rawValue)), selected: selected)
        }
        .buttonStyle(.plain)
    }

    private var visualStyleMenu: some View {
        Menu {
            Picker("Visual Style", selection: $filters.visualStyle) {
                Text("All").tag(nil as CompanionDiscoverFilter.VisualStyle?)
                ForEach(CompanionDiscoverFilter.VisualStyle.allCases, id: \.self) { style in
                    Text(LocalizedStringKey(style.rawValue)).tag(Optional(style))
                }
            }
        } label: {
            filterChip(
                Text(LocalizedStringKey(filters.visualStyle?.rawValue ?? "Visual Style")),
                selected: filters.visualStyle != nil, showsChevron: true
            )
        }
    }

    private var ageRangeMenu: some View {
        Menu {
            Picker("Age range", selection: $filters.ageRange) {
                Text("All").tag(nil as CompanionDiscoverFilter.AgeRange?)
                ForEach(CompanionDiscoverFilter.AgeRange.allCases, id: \.self) { range in
                    Text(verbatim: range.rawValue).tag(Optional(range))
                }
            }
        } label: {
            let title = filters.ageRange.map { Text(verbatim: $0.rawValue) } ?? Text("Age range")
            filterChip(title, selected: filters.ageRange != nil, showsChevron: true)
        }
    }

    private func filterChip(_ title: Text, selected: Bool, showsChevron: Bool = false) -> some View {
        HStack(spacing: 5) {
            title
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
        }
        .font(VeloraRedesign.sans(13, .medium))
        .foregroundStyle(selected ? VeloraRedesign.ctaText : Color.white.opacity(0.75))
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(
            selected ? AnyShapeStyle(VeloraRedesign.ctaGradient) : AnyShapeStyle(VeloraRedesign.inputFill),
            in: Capsule()
        )
        .overlay(Capsule().stroke(VeloraRedesign.border, lineWidth: 1))
        .shadow(color: selected ? VeloraRedesign.shadowRose.opacity(0.45) : .clear, radius: 12, x: 0, y: 4)
    }

    @ViewBuilder
    private var filteredResults: some View {
        let cards = visibleCards
        filtersBar
            .padding(.bottom, 16)
        HStack {
            let title = filters.category == .all ? LocalizedStringKey("Search Results") : LocalizedStringKey(filters.category.rawValue)
            Text(title)
                .font(VeloraRedesign.display(20, .semibold))
                .foregroundStyle(VeloraRedesign.text)
            if !submittedQuery.isEmpty && nextPublicCursor == nil {
                Text("\(cards.count)")
                    .font(VeloraRedesign.sans(11, .semibold))
                    .foregroundStyle(VeloraRedesign.textMuted)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        if cards.isEmpty {
            emptySearchState
                .padding(.horizontal, 16)
        } else {
            cardsGrid(cards)
                .padding(.horizontal, 16)
        }
    }

    private func sectionHeading(_ title: LocalizedStringKey, trailing: LocalizedStringKey? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(VeloraRedesign.display(23, .semibold))
                .tracking(0.92)
                .foregroundStyle(VeloraRedesign.text)
            Spacer()
            if let trailing {
                Text(trailing)
                    .font(VeloraRedesign.sans(11.5, .heavy))
                    .tracking(1.15)
                    .foregroundStyle(VeloraRedesign.champagne)
            }
        }
        .padding(.horizontal, 2)
        .accessibilityAddTraits(.isHeader)
    }

    /// Tonight's picks in their assigned order.
    private func showcaseSection(_ showcase: [DiscoverCardEntry]) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            sectionHeading("Tonight's picks")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                ForEach(showcase) { card in
                    companionCell(card, aspectRatio: 3.0 / 3.8, badge: showcaseBadge(for: card))
                }
            }
        }
    }

    @State private var companionToDelete: CompanionProfile?
    @State private var showDeleteAlert = false

    /// Two-column card grid. `aspectRatio` defaults to the redesign
    /// all-companions ratio 3:3.9; the showcase passes 3:3.8 with a badge.
    private func cardsGrid(
        _ cards: [DiscoverCardEntry],
        spacing: CGFloat = 14,
        aspectRatio: CGFloat = 3.0 / 3.9,
        badge: ((DiscoverCardEntry) -> CompanionGridCard.ShowcaseBadge?)? = nil
    ) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: spacing), GridItem(.flexible(), spacing: spacing)], spacing: spacing) {
            ForEach(cards) { card in
                companionCell(card, aspectRatio: aspectRatio, badge: badge.flatMap { $0(card) })
            }
        }
    }

    private func companionCell(
        _ card: DiscoverCardEntry,
        aspectRatio: CGFloat = 3.0 / 3.9,
        badge: CompanionGridCard.ShowcaseBadge? = nil
    ) -> some View {
        let companion = card.profile
        return Button {
            onSelect(card, .detail)
        } label: {
            CompanionGridCard(
                companion: companion,
                usageCount: usageCount(for: companion),
                discoverReason: card.reason,
                showsLegacyRankingBadges: serverCards == nil,
                aspectRatio: aspectRatio,
                showcaseBadge: badge,
                showsCreator: badge == nil
            )
        }
        .buttonStyle(.plain)
        .anchorPreference(key: DiscoverVisibilityKey.self, value: .bounds) { anchor in
            guard let attribution = card.attribution else { return [:] }
            return [attribution: anchor]
        }
        .contextMenu {
            Button {
                onSelect(card, .detail)
            } label: {
                Label("View Profile", systemImage: "person.crop.circle")
            }
            Button {
                onSelect(card, .chatconvo)
            } label: {
                Label("Start Chat", systemImage: "bubble.left.fill")
            }
            Divider()
            Button(role: .destructive) {
                companionToDelete = companion
                showDeleteAlert = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func usageCount(for companion: CompanionProfile) -> Int? {
        if !companion.isOfficial, case let .published(_, publicID, _) = companion.publishState {
            return max(publicCompanionsByID[publicID]?.usageCount ?? 0, companionStats["pub-\(publicID)"]?.users ?? 0)
        }
        return companionStats[companion.id]?.users
    }

    private var emptySearchState: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(VeloraPalette.muted)
                .frame(width: 48, height: 48)
                .background(Color.white.opacity(0.06), in: Circle())
            Text("No companions found")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            Text("Try a name, style, mood, or relationship tag.")
                .font(.system(size: 12))
                .foregroundStyle(VeloraPalette.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.08)))
    }

    private func matchesSearch(_ companion: CompanionProfile) -> Bool {
        let query = submittedQuery.lowercased()
        guard !query.isEmpty else { return true }
        // Field-wise with early exit; joining and lowercasing every
        // field of every companion per keystroke was the expensive part.
        let fields = [
            companion.name, companion.displayName, companion.callName,
            companion.subtitle, companion.relationshipStyle,
            companion.systemPromptProfile
        ]
        if fields.contains(where: { $0.lowercased().contains(query) }) { return true }
        return companion.personalityTags.contains { $0.lowercased().contains(query) }
    }

}

/// Fetches a fixed story line that was synthesized ahead of time.
/// This request does not spend Energy.
private enum StorySpaceVoice {
    static func fetch(role: String, text: String) async -> Data? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        var request = URLRequest(url: GatewayBaseURL.current.appendingPathComponent("v1/story-voice"))
        request.timeoutInterval = 8
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authorization = BackendAuth.authorizationHeader {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["role": role, "text": line])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count > 100 else { return nil }
            return data
        } catch {
            return nil
        }
    }
}

/// Fixed space lines are downloaded once and replayed from memory.
/// Model replies miss the cache and synthesize when the text arrives.
@MainActor
private final class SpaceVoiceCache {
    private var audio: [String: Data] = [:]
    private var pending: [String: Task<Data?, Never>] = [:]

    func prefetch(_ text: String, companion: CompanionProfile, runtime: VeloraRuntimeState) async {
        _ = await loadPrepared(text, companion: companion, runtime: runtime)
    }

    func speak(_ text: String, live: Bool, companion: CompanionProfile, runtime: VeloraRuntimeState) async -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return false }
        if let cached = audio[line] { return await runtime.playSpaceVoice(cached) }
        if let pending = pending[line], let cached = await pending.value, !cached.isEmpty {
            audio[line] = cached
            return await runtime.playSpaceVoice(cached)
        }
        if !live {
            // Fixed story lines are already synthesized on the server.
            // Playing them does not spend Energy.
            guard let prepared = await loadPrepared(line, companion: companion, runtime: runtime) else { return false }
            return await runtime.playSpaceVoice(prepared)
        }
        // Model replies change every time, so they are synthesized now and billed
        // under the existing voice rules.
        return await runtime.speak(line, companion: companion, userInitiated: false, spaceAutoplay: true)
    }

    private func loadPrepared(_ text: String, companion: CompanionProfile, runtime: VeloraRuntimeState) async -> Data? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }
        if let cached = audio[line] { return cached }
        if let pending = pending[line] { return await pending.value }
        let task = Task { @MainActor in
            await runtime.preparedSpaceVoice(line, companion: companion)
        }
        pending[line] = task
        let data = await task.value
        pending[line] = nil
        if let data, !data.isEmpty { audio[line] = data }
        return data
    }
}

private struct StorySpaceDestination: Identifiable {
    let id = UUID()
    let account: String
    let companion: CompanionProfile
    /// Non-nil for a published remote episode; nil is the bundled act.
    var remoteSummary: SpaceEpisodeSummary? = nil

    var route: SpacePresentationRoute { SpacePresentationRoute(summary: remoteSummary) }
}

/// Own the presentation in the root hierarchy. A paged TabView, account
/// refresh or UIKit modal dismissal cannot write nil back into this route.
private struct StorySpacePresenter: ViewModifier {
    let runtime: VeloraRuntimeState

    func body(content: Content) -> some View {
        let route = runtime.presentedSpace
        ZStack {
            content
                .allowsHitTesting(route == nil)
                .accessibilityHidden(route != nil)
            if let route {
                Group {
                    if let summary = route.remoteSummary {
                        RemoteStorySpaceHost(account: route.account, companion: route.companion,
                                             runtime: runtime, summary: summary,
                                             seriesLink: runtime.seriesLink(for: route),
                                             close: { runtime.closeSpace(id: route.id) })
                    } else {
                        StorySpaceHost(account: route.account, companion: route.companion, runtime: runtime,
                                       seriesLink: runtime.seriesLink(for: route),
                                       close: { runtime.closeSpace(id: route.id) })
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
                .accessibilityAction(.escape) { runtime.closeSpace(id: route.id) }
                .id(route.id)
                .zIndex(1)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .didSignOutAccount)) { _ in
            runtime.reconcileSpaceOwner()
        }
        .onReceive(NotificationCenter.default.publisher(for: .didEnterGuestLocal)) { _ in
            runtime.reconcileSpaceOwner()
        }
    }
}

/// All three entry points share the same story, identity checks and image sources.
private struct StorySpaceHost: View {
    let account: String
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    @Environment(\.catalogAvatarFiles) private var files
    let seriesLink: SpaceSeriesLink
    let close: () -> Void
    @State private var pilot = SharedStoryPilot.shared
    @State private var showEnergyStore = false
    @State private var showVoiceCall = false
    @State private var voiceCache = SpaceVoiceCache()

    private struct Entry {
        let initial: StorySpaceAct.Node
        let stayed: Bool
    }
    @State private var entry: Entry?
    @State private var loadFailed = false

    var body: some View {
        if let role = companion.flagship, pilot.canPlay(companion, account: account),
           let act = role.spaceAct, !loadFailed {
            if let entry {
                space(role, act: act, entry: entry)
            } else {
                // Each entry point already opened the save. Read it once,
                // outside body, so saving a choice cannot replace the scene
                // under its still-playing reply.
                ProgressView().task {
                    guard let initial = pilot.currentNode(in: act, account: account, role: role) else {
                        loadFailed = true
                        return
                    }
                    entry = Entry(initial: initial, stayed: initial.stage == .ending &&
                                  pilot.stayed(in: act, account: account, companion: companion))
                }
            }
        } else {
            VStack(spacing: 16) {
                Text("This scene could not be opened.")
                    .font(.headline)
                Button("Close", action: close)
                    .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
        }
    }

    private func space(_ role: FlagshipRole, act: StorySpaceAct, entry: Entry) -> some View {
        SharedStoryView(role: role, act: act, initial: entry.initial, artwork: artwork(role),
                        stayedInitially: entry.stayed,
                        commit: { option, text, custom in
                try pilot.advance(in: act, option: option, text: text, custom: custom,
                                  companion: companion, account: account)
            }, advanceScene: { node, chinese in
                try pilot.advanceScene(in: act, from: node.id, companion: companion, account: account) {
                    let stayedNow = pilot.stayed(in: act, account: account, companion: companion)
                    let line: String
                    if role == .vivienne, stayedNow {
                        line = chinese ? "灯还亮着。……你还在吗？" : "The light’s still on. …Are you still here?"
                    } else {
                        guard let handoff = node.handoff else { throw CocoaError(.fileReadCorruptFile) }
                        line = handoff.text(chinese: chinese)
                    }
                    try runtime.deliverStoryClosing(line, event: act.closingEvent,
                                                    companion: companion, account: account)
                }
            }, reply: { text, history, scene, shots in
                await runtime.spaceReply(companion: companion, account: account, text: text,
                                         history: history, scene: scene, shots: shots)
            }, speak: { text, live in
                await voiceCache.speak(text, live: live, companion: companion, runtime: runtime)
            }, prefetch: { text in
                await voiceCache.prefetch(text, companion: companion, runtime: runtime)
            }, seriesLink: seriesLink, callPresented: $showVoiceCall, close: close)
            .id([account, role.storyID])
            .onAppear { runtime.outOfEnergyAlertInSpace = true }
            .onDisappear { runtime.outOfEnergyAlertInSpace = false }
            // The space covers the root view, so the out-of-Energy alert
            // must be presented here or an empty wallet fails silently:
            // no voice, no photo, no prompt (owner report 2026-12-25).
            // Cancel keeps the space open for text chat.
            .alert("Not enough Energy", isPresented: Binding(
                get: { runtime.outOfEnergyAlertPresented },
                set: { runtime.outOfEnergyAlertPresented = $0 }
            )) {
                Button("Top up Energy") {
                    // Let the alert finish dismissing before the sheet
                    // presents, or SwiftUI drops the sheet.
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        showEnergyStore = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Top up Energy to keep using voice and photos. You can keep chatting in text without it.")
            }
            .sheet(isPresented: $showEnergyStore) {
                CreditsStoreScreen(runtime: runtime, onBack: { showEnergyStore = false })
            }
            .fullScreenCover(isPresented: $showVoiceCall) {
                VoiceCallScreen(companion: companion, runtime: runtime,
                                onBack: { showVoiceCall = false },
                                onNavigate: { _ in showVoiceCall = false })
            }
    }

    private func artwork(_ role: FlagshipRole) -> StoryArtwork {
        let catalog = runtime.visibleCatalogRoles?.map(\.companion) ?? runtime.publicCompanions
        let item = catalog.first { FlagshipRole(catalogID: $0.id) == role }
        var url = files[companion.id]?.url ?? StorySpaceAct.secureURL(item?.avatarURL)
            ?? StorySpaceAct.secureURL(companion.remoteAvatarURL)
        if url == nil {
            switch companion.avatarSource {
            case .localImage(let name): url = CompanionAvatarStore().fileURL(for: name)
            case .generatedImage(let remote, _): url = StorySpaceAct.secureURL(remote)
            case .bundledAsset: break
            }
        }
        return StoryArtwork(avatar: url, seed: CompanionImage.seedAsset(for: companion),
                            photos: item?.emotionPhotos ?? [:])
    }
}

/// Remote published episode in the same space player as the bundled
/// acts. Entry starts from a list summary: the full package is
/// fetched from the detail endpoint first (a summary has no nodes to
/// play), then assets are prepared. Progress, memory markers and the
/// closing handoff follow the bundled paths, isolated per account,
/// role, episode and version. Entry waits only for the first scene's
/// assets (bounded), the rest prefetches in the background, and a
/// weak network can always exit or retry instead of spinning.
private struct RemoteStorySpaceHost: View {
    let account: String
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    let summary: SpaceEpisodeSummary
    let seriesLink: SpaceSeriesLink
    /// Same close path as the bundled space: the root presenter
    /// clears the route (id-guarded) and stops speech.
    let close: () -> Void
    @Environment(\.catalogAvatarFiles) private var files
    @Environment(\.locale) private var locale
    @State private var prepared: PreparedRemoteEpisode?
    @State private var initial: StorySpaceAct.Node?
    @State private var progress: SpaceEpisodeProgress?
    @State private var showEnergyStore = false
    @State private var showVoiceCall = false
    @State private var failed = false
    @State private var unpublished = false
    @State private var attempt = 0
    @State private var voiceCache = SpaceVoiceCache()
    /// Set when the host leaves the hierarchy, including while the
    /// episode is still loading: a prepare finishing afterwards
    /// must not start a prefetch nobody can cancel.
    @State private var hostGone = false

    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }

    var body: some View {
        Group {
            if let role = companion.flagship, let prepared, let initial {
                space(role, prepared: prepared, initial: initial)
            } else if failed {
                // Weak network / unpublished: exit or retry, never a
                // spinner with no way out. Closing reloads the
                // list, so an unpublished row disappears there too.
                VStack(spacing: 16) {
                    Text(unpublished
                         ? (zh ? "这一篇已经下架。" : "This episode is no longer available.")
                         : (zh ? "暂时没能打开这一篇，网络可能不太好。"
                               : "Couldn’t open this episode. The network may be weak."))
                        .multilineTextAlignment(.center)
                    if !unpublished {
                        Button(zh ? "重试" : "Retry") {
                            failed = false
                            attempt += 1
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Button(zh ? "关闭" : "Close") { close() }
                        .buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
            } else {
                VStack(spacing: 16) {
                    ProgressView()
                    Button(zh ? "取消" : "Cancel") { close() }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
                .task(id: attempt) { await prepare() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .didSignOutAccount)) { _ in close() }
        .onChange(of: ProactivePreferencesStore.shared.account) { _, _ in
            if !AccountLocalCache.isStillCurrent(account) { close() }
        }
        .onDisappear {
            // Also fires while still loading, before `prepared`
            // exists: hostGone stops the finishing prepare from
            // starting an orphan prefetch (see prepare()).
            hostGone = true
            prepared?.stopVoice()
            prepared?.cancelPrefetch()
        }
    }

    private func prepare() async {
        guard let role = companion.flagship, prepared == nil, !failed else {
            if companion.flagship == nil { close() }
            return
        }
        // Summary in, full package out. A failed fetch offers retry
        // or exit; an unpublished episode (404/410, caches already
        // purged by the service) says so and exits to a refreshed
        // list.
        let episode: SpaceEpisode
        do {
            episode = try await SpaceEpisodeService.shared.episode(
                id: summary.episodeId, version: summary.version)
        } catch SpaceEpisodeServiceError.unpublished(_) {
            unpublished = true
            failed = true
            return
        } catch {
            if !Task.isCancelled { failed = true }
            return
        }
        guard episode.episodeId == summary.episodeId,
              episode.version == summary.version,
              episode.flagshipRole == role,
              AccountLocalCache.isStillCurrent(account) else {
            failed = true
            return
        }
        var state = RemoteSpaceEpisodeProgressStore.load(
            account: account, role: role, episode: episode)
            ?? SpaceEpisodeProgress(episode: episode)
        // Where entry lands decides which assets are first-scene:
        // a resumed or completed episode prioritises its own scene,
        // not the opening.
        let initialNodeId: String?
        if !episode.layout.resume {
            state.restart(startNodeId: episode.startNode?.id)
            initialNodeId = episode.startNode?.id
        } else if state.isCompleted {
            initialNodeId = state.endingNodeId
                ?? episode.endingNodes.first?.id ?? episode.startNode?.id
        } else {
            initialNodeId = state.nodeId ?? episode.startNode?.id
        }
        let chapter = SpaceRelationship.Chapter(role: role, episodeID: episode.episodeId)
        if let chapter, !SharedStoryPilot.shared.visible(chapter, account: account, chat: false) {
            close()
            return
        }
        let loaded = await PreparedRemoteEpisode.prepare(
            episode, initialNodeId: initialNodeId)
        guard !hostGone, !Task.isCancelled,
              AccountLocalCache.isStillCurrent(account) else {
            loaded.cancelPrefetch()
            return
        }
        let act = loaded.act
        let start = act.node(act.start) ?? act.nodes.first
        let node = initialNodeId.flatMap { act.node($0) } ?? start
        progress = state
        RemoteSpaceEpisodeProgressStore.save(state, account: account, role: role)
        initial = node
        prepared = loaded
        if let chapter, node != nil {
            SharedStoryPilot.shared.updateLine(account: account) { $0.didOpen(chapter) }
        }
    }

    private func space(_ role: FlagshipRole, prepared: PreparedRemoteEpisode,
                       initial: StorySpaceAct.Node) -> some View {
        let episode = prepared.episode
        let layout = episode.layout
        return SharedStoryView(
            role: role, act: prepared.act, initial: initial, artwork: artwork(role),
            stayedInitially: progress?.choseStay ?? false,
            commit: { option, text, _ in
                try commit(option: option, text: text, role: role)
            }, advanceScene: { node, chinese in
                try advanceScene(node: node, chinese: chinese, role: role, act: prepared.act)
            }, reply: { text, history, scene, shots in
                await runtime.spaceReply(companion: companion, account: account, text: text,
                                         history: history, scene: scene, shots: shots)
            }, speak: { text, live in
                if live {
                    return await voiceCache.speak(text, live: true,
                                                  companion: companion, runtime: runtime)
                }
                // Ready pre-recorded audio always speaks, even when
                // the package carries a leftover autoVoice: false from
                // preview authoring (see effectiveAutoVoice). A
                // subtitle-only package returns false so the player
                // holds the line for a readable dwell (tap to
                // continue) instead of flashing past it.
                guard episode.effectiveAutoVoice else { return false }
                return await prepared.speak(text)
            }, prefetch: { text in
                await prepared.prefetch(text)
            },
            // Visibility only. layout.optionsStyle ("swipe"/"list")
            // is recorded from the package but intentionally does not
            // change the player: both styles use the existing swipe
            // visuals (UI freeze).
            showsOptions: layout.showsOptions,
            showsComposer: layout.composer,
            showsCall: layout.call,
            sfxEnabled: layout.sfx,
            sfxReferences: prepared.sfxReferences,
            usesBundledStayEnding: false,
            endingSuggestions: layout.endingSuggestions?.map { $0.text(chinese: zh) },
            optionTags: Dictionary(
                episode.nodes.flatMap { node in
                    node.options.compactMap { option in
                        option.tagText.map { (node.id + "/" + option.id, $0) }
                    }
                },
                uniquingKeysWith: { first, _ in first }),
            bgmOverride: prepared.musicReference,
            respectActMusic: true,
            voiceTimeoutSeconds: 60,
            remoteEpisode: true,
            seriesLink: seriesLink,
            callPresented: $showVoiceCall,
            close: close)
            .id([account, episode.episodeId, String(episode.version)])
            .onAppear { runtime.outOfEnergyAlertInSpace = true }
            .onDisappear {
                runtime.outOfEnergyAlertInSpace = false
                prepared.stopVoice()
                prepared.cancelPrefetch()
            }
            .alert("Not enough Energy", isPresented: Binding(
                get: { runtime.outOfEnergyAlertPresented },
                set: { runtime.outOfEnergyAlertPresented = $0 }
            )) {
                Button("Top up Energy") {
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        showEnergyStore = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Top up Energy to keep using voice and photos. You can keep chatting in text without it.")
            }
            .sheet(isPresented: $showEnergyStore) {
                CreditsStoreScreen(runtime: runtime, onBack: { showEnergyStore = false })
            }
            .fullScreenCover(isPresented: $showVoiceCall) {
                VoiceCallScreen(companion: companion, runtime: runtime,
                                onBack: { showVoiceCall = false },
                                onNavigate: { _ in showVoiceCall = false })
            }
    }

    private func commit(option: StorySpaceAct.Option, text: String, role: FlagshipRole) throws {
        guard var state = progress, let episode = prepared?.episode else {
            throw CocoaError(.fileWriteUnknown)
        }
        // The saved node is authoritative; fall back to any node carrying
        // this option id so a resumed save can never wedge the space.
        let node = episode.nodes.first {
            $0.id == state.nodeId && $0.options.contains { $0.id == option.id }
        } ?? episode.nodes.first { $0.options.contains { $0.id == option.id } }
        guard let node, let actual = node.options.first(where: { $0.id == option.id }) else {
            throw CocoaError(.fileWriteUnknown)
        }
        state.recordChoice(nodeId: node.id, option: actual, chinese: zh,
                           choiceSubject: episode.choiceSubject.text(chinese: zh))
        progress = state
        RemoteSpaceEpisodeProgressStore.save(state, account: account, role: role)
        RemoteSpaceEpisodeMemory.write(episode: episode, companion: companion,
                                       account: account, progress: state, chinese: zh)
    }

    private func advanceScene(node: StorySpaceAct.Node, chinese: Bool,
                              role: FlagshipRole, act: StorySpaceAct) throws {
        guard node.stage == .ending, var state = progress,
              let episode = prepared?.episode else {
            throw CocoaError(.fileWriteUnknown)
        }
        if state.isCompleted, state.endingNodeId == node.id { return }
        let handoff = episode.node(node.id)?.handoff?.text(chinese: chinese)
            ?? node.handoff?.text(chinese: chinese)
            ?? episode.callback.text(chinese: chinese)
        // Deliver into chat first; only then mark completed, so a failed
        // delivery stays retryable on re-entry instead of being lost.
        try runtime.deliverStoryClosing(handoff, event: act.closingEvent,
                                        companion: companion, account: account)
        state.complete(endingNodeId: node.id, handoff: handoff,
                       choiceSubject: episode.choiceSubject.text(chinese: chinese))
        progress = state
        RemoteSpaceEpisodeProgressStore.save(state, account: account, role: role)
        let id = RemoteSpaceEpisodeMemory.write(episode: episode, companion: companion,
                                               account: account, progress: state, chinese: chinese)
        if let chapter = SpaceRelationship.Chapter(role: role, episodeID: episode.episodeId) {
            SharedStoryPilot.shared.updateLine(account: account) { $0.complete(chapter, memoryID: id) }
        }
    }

    private func artwork(_ role: FlagshipRole) -> StoryArtwork {
        let catalog = runtime.visibleCatalogRoles?.map(\.companion) ?? runtime.publicCompanions
        let item = catalog.first { FlagshipRole(catalogID: $0.id) == role }
        var url = files[companion.id]?.url ?? StorySpaceAct.secureURL(item?.avatarURL)
            ?? StorySpaceAct.secureURL(companion.remoteAvatarURL)
        if url == nil {
            switch companion.avatarSource {
            case .localImage(let name): url = CompanionAvatarStore().fileURL(for: name)
            case .generatedImage(let remote, _): url = StorySpaceAct.secureURL(remote)
            case .bundledAsset: break
            }
        }
        return StoryArtwork(avatar: url, seed: CompanionImage.seedAsset(for: companion),
                            photos: item?.emotionPhotos ?? [:])
    }
}

private extension VeloraRuntimeState {
    func spaceReply(companion: CompanionProfile, account: String, text: String,
                    history: [StoryLine], scene: String, shots: [String]) async -> String? {
        guard !isStreaming, AccountLocalCache.isStillCurrent(account), !Task.isCancelled else { return nil }
        // Space replies use the same chat turn and relationship context as ordinary talk.
        // streamReply checks the allowance once for this turn.
        let context = history.enumerated().map { i, line in
            FigmaChatMessage(id: i, fromUser: line.user, kind: .text(line.text), time: "")
        }
        let shotList = shots.isEmpty ? "none" : shots.joined(separator: ", ")
        let chinese = text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        let instruction = """
        Current scene: \(scene). Stay in character. Answer the user in their language in one or two \
        short spoken lines. \(chinese ? "The user wrote Chinese. Reply only in Chinese." : "") \
        Keep the scene here. Leave decisions to the user. \
        End with exactly one tag from this list: \(shotList). Use the form [shot:name]. \
        Pick the picture that matches this reply. Do not mention the tag in the spoken line.
        """
        var result = ""
        let sent = await streamReply(companion: companion, messages: context, userText: text,
                                     sceneInstruction: instruction) { result += $0 }
        guard sent, !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return nil }
        let parsed = StoryShot.parse(result)
        var spoken = EmotionTags.strip(parsed.text).trimmingCharacters(in: .whitespacesAndNewlines)
        // Older gateways answered a short space turn with this English safety
        // line. Keep the space in the user's language until that host is updated.
        if chinese, spoken.contains("I can't go there"), spoken.contains("right here with you") {
            spoken = "这句我接不住。我还在这儿。今晚你真正想说的，告诉我。"
        }
        guard !spoken.isEmpty else { return nil }
        if let shot = parsed.shot { return spoken + " [shot:\(shot)]" }
        return spoken
    }
}


/// A fixed lineup, independent of server slots, feed rotation and ranking.
private struct FlagshipStoryCarousel: View {
    let runtime: VeloraRuntimeState
    let cards: [DiscoverCardEntry]
    let active: Bool
    let onChat: (DiscoverCardEntry) -> Void
    let isSaved: (CompanionProfile) -> Bool
    let onToggleSaved: (CompanionProfile) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @GestureState private var dragging = false
    @State private var selectedID: String?

    @State private var browsing = false

    private struct Rotation: Equatable {
        let ids: [String]
        let current: String
        let running: Bool
    }

    private var rotation: Rotation {
        let ids = cards.map(\.id)
        let current = selectedID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first ?? ""
        return Rotation(ids: ids, current: current,
                        running: active && !browsing && ids.count > 1 && !dragging && runtime.presentedSpace == nil && !voiceOver && !reduceMotion)
    }

    var body: some View {
        let state = rotation
        TabView(selection: Binding(get: { state.current }, set: { selectedID = $0 })) {
            ForEach(cards) { card in
                if let role = card.profile.flagship {
                    page(card, role: role)
                        .tag(card.id)
                }
            }
        }
        .tabViewStyle(.page(indexDisplayMode: cards.count > 1 ? .always : .never))
        .aspectRatio(0.94, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: VeloraRedesign.heroRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VeloraRedesign.heroRadius, style: .continuous)
                .stroke(Color(red: 0.84, green: 0.75, blue: 1.0).opacity(0.8), lineWidth: 1.5)
        }
        .simultaneousGesture(DragGesture(minimumDistance: 6).updating($dragging) { _, value, _ in value = true })
        .task(id: state) {
            // Dragging, a page change, or leaving the foreground cancels the old timer.
            guard state.running, let index = state.ids.firstIndex(of: state.current) else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.38)) {
                selectedID = state.ids[(index + 1) % state.ids.count]
            }
        }
    }

    private func enter(_ card: DiscoverCardEntry) {
        let pilot = SharedStoryPilot.shared
        // Signed out the space runs under guest-local (device-local
        // story state, merged at sign-in) — never drop to plain chat.
        let account = AccountLocalCache.localNamespaceID
        guard pilot.canPlay(card.profile, account: account) else {
            onChat(card)
            return
        }
        runtime.openSpace(card.profile, account: account, entry: .profile)
    }

    private func page(_ card: DiscoverCardEntry, role: FlagshipRole) -> some View {
        let account = AccountLocalCache.localNamespaceID
        return FlagshipSeriesPage(
            runtime: runtime, companion: card.profile, role: role, account: account,
            active: active, browsing: $browsing, enterOpening: { enter(card) },
            isSaved: isSaved, onToggleSaved: onToggleSaved
        )
        .id([account, card.id])
        .anchorPreference(key: DiscoverVisibilityKey.self, value: .bounds) { anchor in
            guard card.id == rotation.current, let attribution = card.attribution else { return [:] }
            return [attribution: anchor]
        }
    }
}

private struct FlagshipSeriesPage: View {
    let runtime: VeloraRuntimeState
    let companion: CompanionProfile
    let role: FlagshipRole
    let account: String
    let active: Bool
    @Binding var browsing: Bool
    let enterOpening: () -> Void
    let isSaved: (CompanionProfile) -> Bool
    let onToggleSaved: (CompanionProfile) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var directory = SpaceDirectory()
    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }
    private var finished: Bool { SharedStoryPilot.shared.hasFinished(role, account: account) }
    private var next: SpaceSeries.Episode? { finished ? directory.shelf?.next() : nil }
    private var refresh: Bool { active && phase == .active && runtime.presentedSpace == nil && finished }

    private var link: SpaceSeriesLink {
        SpaceSeriesLink(account: account, current: nil) { summary in
            guard AccountLocalCache.isStillCurrent(account) else { return }
            if let summary {
                runtime.openRemoteSpace(companion, account: account, summary: summary)
            } else {
                enterOpening()
            }
        }
    }

    private var title: String {
        if !finished { return role.script.title }
        if let next { return next.summary.title.text(chinese: zh) }
        if directory.failed { return zh ? "点开目录重试" : "Open stories to retry" }
        if directory.shelf == nil { return zh ? "故事目录" : "Stories" }
        return zh ? "已追平，故事还会继续" : "All caught up. More to come."
    }

    private var action: String {
        if !finished, !SharedStoryPilot.shared.openingStarted(role, account: account) {
            return zh ? "进入" : "Enter"
        }
        if finished && next == nil { return zh ? "目录" : "Stories" }
        if next?.status == .unread { return zh ? "新篇" : "New" }
        return zh ? "继续" : "Resume"
    }

    private func enter() {
        if !finished { link.select(nil) }
        else if let next { link.select(next.summary) }
        else { directory.showing = true }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Button { enter() } label: {
                    CompanionImage(companion: companion, publicAvatarResolution: .portrait)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .clipped()
                        .overlay {
                            if let next, refresh {
                                SeriesBannerImage(summary: next.summary, directory: directory,
                                                  account: account, role: role)
                                    .id(next.id)
                            }
                        }
                        .overlay {
                            LinearGradient(colors: [.clear, .black.opacity(0.08), .black.opacity(0.84)],
                                           startPoint: .center, endPoint: .bottom)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text([companion.callName, title, action].joined(separator: ", ")))
                .accessibilityIdentifier(role.screenID + ".home.space")
                VStack {
                    HStack {
                        Button { directory.showing = true } label: {
                            Label(zh ? "故事目录 · 持续更新" : "Stories · Ongoing",
                                  systemImage: "list.bullet.rectangle")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(.black.opacity(0.52), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(role.screenID + ".home.directory")
                        Spacer()
                        HeroLikeButton(profile: companion, isSaved: isSaved, onToggleSaved: onToggleSaved)
                    }
                    Spacer()
                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(companion.callName)
                                .font(VeloraRedesign.display(39, .semibold))
                                .lineLimit(1).minimumScaleFactor(0.7)
                            Text(title)
                                .font(VeloraRedesign.sans(17, .semibold))
                                .lineLimit(2).minimumScaleFactor(0.84)
                        }
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                        Spacer(minLength: 0)
                        Button { enter() } label: {
                            HStack(spacing: 7) {
                                Text(action).lineLimit(1)
                                Image(systemName: "arrow.right").font(.system(size: 13, weight: .bold))
                            }
                            .font(VeloraRedesign.sans(15, .bold))
                            .foregroundStyle(VeloraRedesign.ctaText)
                            .padding(.horizontal, 4)
                            .frame(minHeight: 30)
                            .legacyButtonDecoration { label in
                                label.padding(.horizontal, 14).frame(height: 44)
                                    .background(VeloraRedesign.ctaGradient, in: Capsule())
                            }
                        }
                        .nativeProminentGlassButton(tint: VeloraRedesign.rose, legacy: VeloraPressButtonStyle())
                        .fixedSize()
                        .accessibilityLabel(Text(action + ", " + title))
                        .accessibilityIdentifier(role.screenID + ".home.story")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 42)
            }
        }
        .task(id: refresh) {
            if refresh { await directory.load(role: role, account: account) }
        }
        .onChange(of: runtime.presentedSpace?.id) { _, id in
            // Do not offer the previous episode while its replacement is loading.
            if id != nil { directory.invalidate() }
        }
        .onChange(of: directory.showing) { _, shown in browsing = shown }
        .sheet(isPresented: $directory.showing, onDismiss: {
            browsing = false
            directory.dismissed(link)
        }) {
            SpaceDirectorySheet(directory: directory, role: role, link: link, inPlayer: false)
        }
    }
}

private struct SeriesBannerImage: View {
    let summary: SpaceEpisodeSummary
    let directory: SpaceDirectory
    let account: String
    let role: FlagshipRole
    @State private var cover: UIImage?

    var body: some View {
        GeometryReader { geo in
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
        }
        .task {
            do {
                let image = try await PreparedRemoteEpisode.banner(summary)
                guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
                cover = image
            } catch SpaceEpisodeServiceError.unpublished(_) {
                if !Task.isCancelled { await directory.load(role: role, account: account) }
            } catch {
                // Leave the official portrait in place. The title and action still work.
            }
        }
    }
}

/// Glass heart on the featured hero — backed by the real favorites store
/// (runtime.isSaved / toggleSaved), same as the detail screen.
private struct HeroLikeButton: View {
    let profile: CompanionProfile
    let isSaved: (CompanionProfile) -> Bool
    let onToggleSaved: (CompanionProfile) -> Void
    @State private var liked = false

    var body: some View {
        Button {
            onToggleSaved(profile)
            liked = isSaved(profile)
        } label: {
            VeloraHeaderIcon(symbol: liked ? "heart.fill" : "heart", tint: liked ? Color(hex: 0xFF7BA4) : .white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Favorite")
        .onAppear { liked = isSaved(profile) }
    }
}

private struct DiscoverVisibilityKey: PreferenceKey {
    static var defaultValue: [DiscoverAttribution: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [DiscoverAttribution: Anchor<CGRect>],
        nextValue: () -> [DiscoverAttribution: Anchor<CGRect>]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { first, _ in first })
    }
}

/// Auto-loads every remaining page on appear (owner 2026-12-10: no more
/// "Load more" tap — the whole public list shows at once). The `.task(id:)`
/// chain fires once per cursor value: each loaded page updates
/// `nextPublicCursor`, which re-fires the task for the next page until the
/// cursor is nil. A failed page stops the chain (cursor unchanged, task does
/// not re-fire) and leaves a Retry button in place. The root passes
/// nextPublicCursor == nil while the first page is loading, so the loader
/// never mounts mid-load and cannot stall on an in-flight guard.
private struct PublicFeedAutoLoader: View {
    let cursor: String
    let failed: Bool
    let load: @MainActor (String) async -> Void

    var body: some View {
        Group {
            if failed {
                Button("Retry") { Task { await load(cursor) } }
                    .font(VeloraRedesign.sans(14, .semibold))
                    .foregroundStyle(VeloraRedesign.rose)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .veloraGlass(in: Capsule())
                    .shadow(color: VeloraRedesign.shadowViolet.opacity(0.4), radius: 14, x: 0, y: 6)
                    .buttonStyle(VeloraPressButtonStyle())
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .tint(VeloraRedesign.textSecondary)
            }
        }
        .padding(.vertical, 16)
        .task(id: cursor) {
            guard !failed else { return }
            await load(cursor)
        }
    }
}

/// "1.2k" / "3.4M" style compact rendering for social-proof counters.
private /// Per-character photo tone (owner 2026-07-18: 分角色定调). Bright youth
/// characters get daylight energy, warm characters get golden lamplight,
/// dark/mystery personas keep their moody cinema light. Unknown ids
/// (user-created) default to warm.
enum VeloraPhotoTone {
    case bright, warm, dark

    static func tone(for companionId: String) -> VeloraPhotoTone {
        let baseId = companionId.hasPrefix("pub-") ? companionId : companionId.lowercased()
        switch baseId {
        case "mei", "haru", "chloe", "ruby", "felix":
            return .bright
        case "aria", "seraphine", "elise", "ren", "lyra", "dante", "kael", "morgana":
            return .dark
        default:
            return .warm
        }
    }

    var lightingPrompt: String {
        switch self {
        case .bright: return "Bright fresh daylight, vibrant true-to-life colors, airy cheerful mood. "
        case .warm: return "Warm golden-hour glow, cozy inviting mood, well-lit face. "
        case .dark: return "Stylish soft studio light, face clearly lit, rich color tones. "
        }
    }
}

/// Display-time translation for official character content (subtitles,
/// personality tags). Unknown strings (user-created companions) pass
/// through unchanged; system prompts never use this — they stay English.
func veloraContentLocalized(_ s: String) -> String {
    // Official character copy (subtitles/bios/tags) lives in CompanionContent.
    // User-created characters carry the raw creation-option values (tags like
    // "Femme Fatale", relationship styles like "Possessive Partner") — those
    // are already localized in the MAIN table (the creation UI uses them), so
    // fall back to it when CompanionContent has no entry. This makes a
    // restored character's tags/subtitle follow the app language too (owner
    // 2026-07-19), with no new translations needed.
    let miss = "\u{1}__velora_miss__"
    let fromContent = Bundle.main.localizedString(forKey: s, value: miss, table: "CompanionContent")
    if fromContent != miss { return fromContent }
    return Bundle.main.localizedString(forKey: s, value: s, table: nil)
}

/// Creators this device's user has blocked. The public listing endpoints are
/// anonymous, so the personal blocklist is applied client-side; the server
/// keeps its own record for moderation weight.
enum BlockedCreatorStore {
    private static let key = "velora.blockedCreatorIDs"

    static func block(_ creatorId: String) {
        guard !creatorId.isEmpty else { return }
        var ids = Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
        ids.insert(creatorId)
        AccountLocalCache.set(Array(ids).sorted(), forLegacyKey: key)
    }

    static func filtered(_ companions: [PublicCompanionDTO]) -> [PublicCompanionDTO] {
        let ids = ids()
        guard !ids.isEmpty else { return companions }
        return companions.filter { !ids.contains($0.creatorId) }
    }

    static func ids() -> Set<String> {
        Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
    }
}

/// Companions this account has reported. Reporting hides the card
/// immediately on this device (batch 3) instead of waiting for server
/// moderation to take it down; the server report still backs moderation.
enum ReportedCompanionStore {
    private static let key = "velora.reportedCompanionIDs"
    /// Device-level fallback: a report made with no session (signed out,
    /// bootstrap unfinished) has no account namespace to persist into,
    /// so the card would come back on refresh. The device list is always
    /// unioned in, whichever account is active on this device.
    private static let deviceKey = "velora.device.reportedCompanionIDs"

    static func report(_ companionId: String) {
        guard !companionId.isEmpty else { return }
        var ids = Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
        ids.insert(companionId)
        AccountLocalCache.set(Array(ids).sorted(), forLegacyKey: key)
        var deviceIds = Set(UserDefaults.standard.stringArray(forKey: deviceKey) ?? [])
        deviceIds.insert(companionId)
        UserDefaults.standard.set(Array(deviceIds).sorted(), forKey: deviceKey)
    }

    static func filtered(_ companions: [PublicCompanionDTO]) -> [PublicCompanionDTO] {
        let ids = ids()
        guard !ids.isEmpty else { return companions }
        return companions.filter { !ids.contains($0.id) }
    }

    static func ids() -> Set<String> {
        Set(AccountLocalCache.stringArray(forLegacyKey: key) ?? [])
            .union(UserDefaults.standard.stringArray(forKey: deviceKey) ?? [])
    }
}

/// Last known public pool in display order, available before the first network request.
enum PublicCompanionCache {
    static let pageSize = 24
    private static let poolKey = "velora.cache.publicPool"

    static func save(_ list: [PublicCompanionDTO]) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: poolKey)
        }
    }

    static func load() -> [PublicCompanionDTO] {
        guard let data = UserDefaults.standard.data(forKey: poolKey),
              let list = try? JSONDecoder().decode([PublicCompanionDTO].self, from: data) else { return [] }
        return ReportedCompanionStore.filtered(BlockedCreatorStore.filtered(PublicCompanionFeed.merge(cached: [], fetched: list, isComplete: true)))
    }
}

/// Shared color/lighting directive for every image-generation prompt.
/// History: dark moody gens (owner complaint, "黑色系") were countered with
/// "bright natural light" — which FLUX often reads as golden-hour sunlight,
/// producing the sepia "old photo" cast (owner complaint 2026-07-19, "老照片
/// 的黄色系"). Neutral white balance named explicitly is the fix; keep this
/// ONE constant as the single place to tune overall color mood.
enum VeloraImageStyle {
    // HARD ban on the sepia drift (owner 2026-07-19, second ruling: the
    // softened "default unless asked" wording was tried and the yellow cast
    // came straight back — the model needs the explicit prohibition). The
    // only escape hatch kept: a style the user EXPLICITLY requests wins.
    static let freshColor = "Bright neutral daylight, accurate clean white balance, vibrant true-to-life colors, fresh clean look — absolutely no sepia, no yellow tint, no vintage or aged-photo filter (exception: only when the requested scene explicitly asks for a vintage or filtered look)."
}

/// JPEG base64 (≤1024px) of an avatar source for the server upload; nil for a
/// bundled placeholder (nothing of the user's to back up).
func veloraAvatarUploadB64(_ source: CompanionAvatarSource) -> String? {
    switch source {
    case .bundledAsset:
        return nil
    case .localImage(let fileName):
        guard let data = try? Data(contentsOf: CompanionAvatarStore().fileURL(for: fileName)),
              let image = UIImage(data: data) else { return nil }
        return veloraResizedJPEGB64(image, maxDimension: 1024)
    case .generatedImage(let urlString, _):
        guard urlString.hasPrefix("data:"),
              let comma = urlString.firstIndex(of: ","),
              let data = Data(
                  base64Encoded: String(urlString[urlString.index(after: comma)...]),
                  options: .ignoreUnknownCharacters
              ),
              let image = UIImage(data: data) else { return nil }
        return veloraResizedJPEGB64(image, maxDimension: 1024)
    }
}

/// Downscaled JPEG base64 of an image — used for the create-flow face-lock
/// reference (768px) and the avatar server upload (1024px).
func veloraResizedJPEGB64(_ image: UIImage, maxDimension: CGFloat, quality: CGFloat = 0.85) -> String? {
    let scale = min(1, maxDimension / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    // Pixel scale pinned to 1 — the renderer otherwise multiplies by the
    // device's 3x screen scale and "1024px" comes out as 3072px.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(size: size, format: format)
    let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    return resized.jpegData(compressionQuality: quality)?.base64EncodedString()
}

func veloraCompactCount(_ n: Int) -> String {
    if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
    if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
    return "\(n)"
}

/// Redesign card (2026-12-10): 24pt radius, 3:3.9 default ratio (showcase
/// uses 3:3.8), midnight-rose surface + deep shadows, serif name 25/600.
/// `showcaseBadge` renders the HOT / NEW / 精选 pill on showcase cards.
private struct CompanionGridCard: View {
    enum ShowcaseBadge {
        case hot, new, curated

        var label: String {
            switch self {
            case .hot: return "HOT"
            case .new: return "NEW"
            case .curated: return String(localized: "Curated")
            }
        }
    }

    let companion: CompanionProfile
    var usageCount: Int?
    var discoverReason: DiscoverFeedItem.Reason?
    var showsLegacyRankingBadges = true
    var aspectRatio: CGFloat = 3.0 / 3.9
    var showcaseBadge: ShowcaseBadge? = nil
    var showsCreator = false

    private var usageDisplayThreshold: Int {
        companion.isOfficial || !companion.isPubliclyVisible ? 10 : 1
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                VeloraEditorialPortrait(
                    companion: companion, size: geo.size, verticalCrop: 0.16,
                    publicAvatarResolution: .thumbnail
                )
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.42),
                        .init(color: Color(hex: 0x0C0410).opacity(0.86), location: 0.94)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                cardOverlay
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .background(VeloraRedesign.card)
        .clipShape(RoundedRectangle(cornerRadius: VeloraRedesign.cardRadius, style: .continuous))
        // No violet rim or violet shadow (fix 2026-12-11 #9): the
        // draft .card has only the dark drop shadow + a 1px white
        // 13% inset border. The per-card violet rim was what made
        // the whole Companions page read bright violet and childish.
        .overlay(
            RoundedRectangle(cornerRadius: VeloraRedesign.cardRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 1)
        )
        .shadow(color: VeloraRedesign.shadowDeep.opacity(0.7), radius: 12, x: 0, y: 4)
    }

    private static func compactCount(_ n: Int) -> String {
        veloraCompactCount(n)
    }

    private var cardOverlay: some View {
        ZStack(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(companion.callName) · \(companion.age)")
                    .font(VeloraRedesign.display(25, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Text(veloraContentLocalized(companion.subtitle))
                    .font(VeloraRedesign.sans(11.5, .semibold))
                    .lineLimit(2)
                    .foregroundStyle(Color(hex: 0xF0D9E6))
                if showsCreator, case .published(let creator, _, _) = companion.publishState, !creator.isEmpty {
                    Text("by \(creator)")
                        .font(VeloraRedesign.sans(10.5, .bold))
                        .foregroundStyle(Color(hex: 0xE9C9D8))
                        .lineLimit(1)
                }
                if let usageCount, usageCount >= usageDisplayThreshold {
                    // Chats count, not likes: double-bubble icon (fix
                    // 2026-12-11 #8). Favorite heart buttons untouched.
                    Label("\(Self.compactCount(usageCount)) chats", systemImage: "bubble.left.and.bubble.right")
                        .font(VeloraRedesign.sans(11, .bold))
                        .foregroundStyle(Color(hex: 0xFFD9E6))
                        .padding(.top, 4)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .overlay(alignment: .topLeading) {
            Group {
                if let showcaseBadge {
                    showcaseBadgeView(showcaseBadge)
                } else if let discoverReason {
                    Text(discoverReason.localizedLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .veloraGlass(in: Capsule())
                } else if let badge = companion.companionBadges.first(where: {
                    showsLegacyRankingBadges || ($0 != .hot && $0 != .staffPick)
                }) {
                    BadgeChip(badge: badge, style: .compact)
                }
            }
            .padding(10)
        }
    }

    private func showcaseBadgeView(_ badge: ShowcaseBadge) -> some View {
        Text(badge.label)
            .font(VeloraRedesign.sans(9.5, .heavy))
            .tracking(1.3)
            .foregroundStyle(badge == .curated ? VeloraRedesign.energyText : .white)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                badge == .hot ? VeloraRedesign.hotGradient
                    : badge == .new ? VeloraRedesign.newGradient
                    : VeloraRedesign.energyGradient,
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(.white.opacity(0.60), lineWidth: 1))
    }
}

private extension DiscoverFeedItem.Reason {
    var localizedLabel: LocalizedStringKey {
        switch self {
        case .recentActivity: return "Recently active"
        case .newlyPublished: return "Newly published"
        case .curated: return "Curated pick"
        }
    }
}

/// Private | Public slider switch — the highlight capsule slides to the
/// active side (owner design 2026-07-19, replacing a single action button).
/// One presentation authorizes one public submit. Never cached across edits or accounts.
private struct PublicationPrompt: Identifiable {
    let id = UUID()
    let account = AccountLocalCache.accountID
    let companionID: String?
}

private struct PublicationAcceptance {
    let account: String?
    let date: Date
    var isCurrent: Bool { AccountLocalCache.isStillCurrent(account) }
}

struct PublicLicenseSheet: View {
    let onAgree: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Publish this character?").font(.title2.bold())
                    Text("I have the rights to publish this character and agree to the public publishing and distribution license in Section 7 of Velora’s Terms of Service.")
                    Link("Read Section 7 · User-created characters", destination: URL(string: "https://velora.black/terms.html#t7")!)
                        .accessibilityIdentifier("publish.terms")
                    Button {
                        onAgree()
                    } label: {
                        Text("Agree and submit for review").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("publish.agree")
                    Button("Cancel", role: .cancel) { dismiss() }.frame(maxWidth: .infinity)
                }
                .padding(24)
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

private extension View {
    func publicationConsent(_ prompt: Binding<PublicationPrompt?>, companionID: String? = nil,
                            onAgree: @escaping (PublicationAcceptance) -> Void) -> some View {
        sheet(item: prompt) { request in
            PublicLicenseSheet {
                guard prompt.wrappedValue?.id == request.id else { return }
                prompt.wrappedValue = nil
                let acceptance = PublicationAcceptance(account: request.account, date: .now)
                guard acceptance.isCurrent, request.companionID == companionID else { return }
                onAgree(acceptance)
            }
        }
    }
}

private struct VisibilitySwitch: View {
    let isPublicSide: Bool
    let isBusy: Bool
    let onSelect: (Bool) -> Void
    @Namespace private var knob

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                Picker("Visibility", selection: Binding(get: { isPublicSide }, set: onSelect)) {
                    Text("Private").tag(false)
                    Text("Public").tag(true)
                }
                .pickerStyle(.segmented)
                .tint(VeloraPalette.cyan)
                .frame(maxWidth: 176)
                .disabled(isBusy)
            } else {
                legacySwitch
            }
        }
    }

    private var legacySwitch: some View {
        HStack(spacing: 0) {
            segment(String(localized: "Private"), isActive: !isPublicSide, wantsPublic: false)
            segment(String(localized: "Public"), isActive: isPublicSide, wantsPublic: true)
        }
        .padding(3)
        .background(Color.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.10)))
        .opacity(isBusy ? 0.55 : 1)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isPublicSide)
    }

    private func segment(_ title: String, isActive: Bool, wantsPublic: Bool) -> some View {
        Button { onSelect(wantsPublic) } label: {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(isActive ? (wantsPublic ? VeloraPalette.background : .white) : VeloraPalette.muted)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background {
                    if isActive {
                        Capsule()
                            .fill(wantsPublic ? AnyShapeStyle(VeloraPalette.cyanGradient) : AnyShapeStyle(Color.black.opacity(0.60)))
                            .matchedGeometryEffect(id: "knob", in: knob)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

private struct CharacterDetailScreen: View {
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    let onNavigate: (VeloraScreen) -> Void
    let onBack: () -> Void
    var onUpdateCompanion: ((CompanionProfile, PublicationAcceptance?) -> Void)?
    @State private var publicationPrompt: PublicationPrompt?
    var onDeleteCompanion: ((CompanionProfile) -> Void)?
    @State private var liked = false
    @State private var storyPilot = SharedStoryPilot.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var proactive = ProactivePreferencesStore.shared
    @State private var proactiveEnabled = false
    @State private var showEditSheet = false
    @State private var showDeleteAlert = false
    @State private var showNicknameAlert = false
    @State private var nicknameDraft = ""
    @State private var isSwitchingVisibility = false
    @State private var showTakedownAlert = false
    @State private var isTakingDown = false

    private var likesCount: Int {
        runtime.companionStats[companion.id]?.likes ?? 0
    }

    /// Single source of truth for showing the visibility badge + switch, so
    /// they always appear together and every character is treated the same
    /// (owner unification 2026-07-19). Owner manages all; a normal user
    /// manages only their own creations.
    ///
    /// Official characters are excluded outright (owner bug 2026-07-24):
    /// "official" now means permanently-shipped, always-public content —
    /// there is nothing to toggle. Showing the switch on one anyway let an
    /// admin session fire real submit/unpublish network calls against
    /// content that was never meant to move through that pipeline, which is
    /// exactly what made the switch feel slow and unreliable.
    private var canManageVisibility: Bool {
        !companion.isOfficial && (companion.isUserCreated || AdminAccess.isAdmin)
    }


    var body: some View {
        GeometryReader { geometry in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    portrait(height: max(470, geometry.size.height * 0.64))
                    content
                }
            }
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea(edges: .top)
        .onAppear {
            liked = runtime.isSaved(companion)
            VeloraAnalytics.companionViewed(id: companion.id, name: companion.name, isOfficial: companion.isOfficial)
        }
        .onChange(of: proactive.isLegacy, initial: true) { _, isLegacy in
            guard isLegacy else { return }
            proactiveEnabled = ProactiveSettingsStore.isEnabled(for: companion.id)
        }
        .task(id: proactive.account) {
            await proactive.refresh()
            let account = proactive.account
            storyPilot.observe(companion, account: account)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { storyPilot.observe(companion, account: proactive.account) }
        }
        .alert("Delete \(companion.callName)?", isPresented: $showDeleteAlert) {
            Button("Delete", role: .destructive) {
                onDeleteCompanion?(companion)
                onBack()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(companion.isUserCreated
                ? "This will permanently remove \(companion.callName) and all chat history."
                : "This removes \(companion.callName) from your app. Other users are not affected.")
        }
        // Attached to the body (not the panel) so the takedown alert works
        // whether triggered from the "…" menu or the bottom panel.
        .alert("Take down \(companion.callName)?", isPresented: $showTakedownAlert) {
            Button("Take Down", role: .destructive) {
                Task {
                    isTakingDown = true
                    let ok = await runtime.takeDownPublicCompanion(companion)
                    isTakingDown = false
                    if ok { onBack() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This hides the character platform-wide for everyone. Use only for content that violates the rules.")
        }
        .alert("Nickname for \(companion.displayName)", isPresented: $showNicknameAlert) {
            TextField("Nickname", text: $nicknameDraft)
            Button("Save") {
                CompanionNicknameStore.shared.setNickname(nicknameDraft, for: companion.id)
            }
            if CompanionNicknameStore.shared.nickname(for: companion.id) != nil {
                Button("Remove Nickname", role: .destructive) {
                    CompanionNicknameStore.shared.setNickname(nil, for: companion.id)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only you see this name. Everyone else still sees \(companion.displayName).")
        }
        .publicationConsent($publicationPrompt, companionID: companion.id) { acceptance in
            guard !isSwitchingVisibility, !isOnPublicSide, canManageVisibility else { return }
            isSwitchingVisibility = true
            Task {
                defer { isSwitchingVisibility = false }
                await runtime.submitForPublication(companion, acceptance: acceptance)
            }
        }
        .sheet(isPresented: $showEditSheet) {
            EditCompanionSheet(companion: companion, runtime: runtime) { updated, acceptance in
                onUpdateCompanion?(updated, acceptance)
            }
        }
    }

    private func portrait(height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            // The image must never dictate layout width: scaledToFill with only
            // a height constraint reports width = 480 × aspect, so a wide
            // (landscape) avatar inflated the whole detail canvas past the
            // screen edge — content centered off-screen, back button
            // unreachable (owner bug report 2026-07-18, "stuck old page").
            // Overlay content has zero layout influence; the clear plate pins
            // width to the screen and the overflow is clipped.
            Color.clear
                .frame(height: height)
                .overlay {
                    GeometryReader { geometry in
                        VeloraEditorialPortrait(
                            companion: companion, size: geometry.size, verticalCrop: 0.15,
                            publicAvatarResolution: .portrait
                        )
                    }
                }
                .clipped()
            LinearGradient(
                stops: [
                    .init(color: Color(hex: 0x0A040E).opacity(0.40), location: 0),
                    .init(color: .clear, location: 0.30),
                    .init(color: .clear, location: 0.58),
                    .init(color: VeloraRedesign.background, location: 0.99)
                ],
                startPoint: .top, endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 6) {
                if let badge = companion.primaryBadge {
                    HStack(spacing: 6) {
                        BadgeChip(badge: badge, style: .full)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(companion.callName), \(companion.age)")
                        .font(VeloraRedesign.display(52, .semibold))
                        .foregroundStyle(VeloraRedesign.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    if companion.callName != companion.displayName {
                        Text(companion.displayName)
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                }
                // Visibility state right under the name. Shown on the SAME
                // condition as the Visibility panel below so every character
                // is presented consistently — no more "some show it, some
                // don't" (owner unification request 2026-07-19).
                if canManageVisibility {
                    HStack(spacing: 4) {
                        Image(systemName: visibilityIcon)
                            .font(.system(size: 9, weight: .bold))
                        Text(visibilityChipLabel)
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.3)
                    }
                    .foregroundStyle(companion.isPubliclyVisible ? VeloraPalette.cyan : Color.white.opacity(0.85))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.45), in: Capsule())
                }
                Text(veloraContentLocalized(companion.subtitle))
                    .font(VeloraRedesign.displayItalic(20, .medium))
                    .foregroundStyle(VeloraRedesign.rose)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            VStack {
                HStack {
                    VeloraBackButton(action: onBack)
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            runtime.toggleSaved(companion)
                            liked = runtime.isSaved(companion)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: liked ? "heart.fill" : "heart")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(liked ? VeloraPalette.primary : .white)
                                if likesCount >= 10 {
                                    Text(veloraCompactCount(likesCount))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(.horizontal, likesCount >= 10 ? 11 : 0)
                            .frame(minWidth: GlassCircleButton.diameter, minHeight: GlassCircleButton.diameter)
                            .modifier(VeloraControlGlass(cornerRadius: GlassCircleButton.diameter / 2))
                        }
                        .buttonStyle(.plain)
                        Menu {
                            Button {
                                nicknameDraft = CompanionNicknameStore.shared.nickname(for: companion.id) ?? ""
                                showNicknameAlert = true
                            } label: {
                                Label("Set Nickname", systemImage: "tag")
                            }
                            if companion.isUserCreated || AdminAccess.isAdmin {
                                Button { showEditSheet = true } label: {
                                    Label("Edit Character", systemImage: "pencil")
                                }
                            }
                            if !companion.isUserCreated {
                                ShareLink(item: "Check out \(companion.displayName) on Velora!") {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                            }
                            // Owner-only platform takedown, in the menu so it's
                            // reachable without scrolling (owner report
                            // 2026-07-19). Shown for the owner on any public
                            // character; the server still verifies the owner
                            // Apple ID before hiding it for everyone.
                            if AdminAccess.isAdmin, companion.isPubliclyVisible {
                                Button(role: .destructive) { showTakedownAlert = true } label: {
                                    Label("Take Down (Admin)", systemImage: "shield.lefthalf.filled")
                                }
                            }
                            // Everyone can delete any character; officials
                            // only disappear from this device (same logic as
                            // nicknames — owner decision 2026-07-16).
                            Divider()
                            Button(role: .destructive) { showDeleteAlert = true } label: {
                                Label("Delete Character", systemImage: "trash")
                            }
                        } label: {
                            VeloraHeaderIcon(symbol: "ellipsis")
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 56)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(companion.personalityTags, id: \.self) { tag in
                        Text(veloraContentLocalized(tag))
                            .font(VeloraRedesign.sans(11.5, .bold))
                            .foregroundStyle(VeloraRedesign.text)
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                            .background(VeloraRedesign.card, in: Capsule())
                            .overlay(Capsule().strokeBorder(VeloraRedesign.border))
                    }
                }
            }
            .padding(.bottom, 15)

            if let role = companion.flagship {
                Text(role.script.signature)
                    .font(VeloraRedesign.display(19, .semibold))
                    .foregroundStyle(VeloraRedesign.text)
                    .padding(.bottom, 10)
            }
            Text(veloraContentLocalized(companion.figmaBio))
                .font(VeloraRedesign.sans(14.5))
                .lineSpacing(6)
                .foregroundStyle(VeloraRedesign.textSecondary)
                .padding(.bottom, 19)

            statsRow.padding(.bottom, 24)
            actionButtons.padding(.bottom, 16)
            if let role = companion.flagship, storyPilot.canPlay(companion, account: AccountLocalCache.localNamespaceID) {
                let account = AccountLocalCache.localNamespaceID
                Button {
                    // Finished story still re-enters her space (owner 2026-12-25).
                    runtime.openSpace(companion, account: account, entry: .profile)
                } label: {
                    Label(role.script.title, systemImage: "moon.stars")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(role.screenID + ".profile")
                .padding(.bottom, 16)
            }
            if companion.flagship != nil {
                RemoteSpaceEpisodeSection(
                    companion: companion,
                    account: AccountLocalCache.localNamespaceID,
                    bottomPadding: 16,
                    spacePresented: runtime.presentedSpace != nil
                ) { summary, account in
                    runtime.openRemoteSpace(companion, account: account, summary: summary)
                }
            }
            mediaPanel.padding(.bottom, 16)
            proactivePanel.padding(.bottom, 16)
            // Same condition as the name badge — the two always appear
            // together, so every character is presented identically.
            if canManageVisibility {
                visibilityPanel.padding(.bottom, 16)
            }
            if let error = runtime.publicationReviewErrors[companion.id] {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.destructive)
                    .padding(.bottom, 16)
            }
            // Owner-only platform takedown: shown to the owner account on any
            // PUBLIC character (so it can be exercised on the owner's own and
            // on other creators' violating characters alike). Takedown hides
            // the character for everyone, including existing adopters.
            if AdminAccess.isAdmin, companion.isPubliclyVisible {
                adminTakedownPanel.padding(.bottom, 16)
            }
            if companion.isPremium {
                premiumPrompt
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 32)
        .background(VeloraRedesign.background)
    }

    private var adminTakedownPanel: some View {
        GlassPanel {
            HStack(spacing: 12) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color(hex: 0xb23b3b), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Admin: Take Down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Removes this character for ALL users, including people already chatting.")
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                }
                Spacer()
                Button {
                    showTakedownAlert = true
                } label: {
                    Text(isTakingDown ? "…" : "Take Down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(Color(hex: 0xb23b3b), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isTakingDown)
            }
            .padding(16)
        }
    }

    private var statsRow: some View {
        HStack(spacing: 10) {
            DetailStat(label: "Images", value: String(localized: runtime.tier == .free ? "Standard" : "HD"))
            DetailStat(label: "Memories", value: String(localized: "Editable"))
            DetailStat(label: "Voice", value: String(localized: runtime.tier == .free ? "Off" : "Enabled"))
        }
    }

    private var actionButtons: some View {
        // Live hidden until companions can carry their own Live2D models —
        // today's Live is one standalone host, unrelated to this profile.
        HStack(spacing: 10) {
            Button { onNavigate(.chatconvo) } label: {
                Label("Start chatting", systemImage: "bubble.left")
                    .font(VeloraRedesign.sans(15.5, .heavy))
                    .foregroundStyle(VeloraRedesign.ctaText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .legacyButtonDecoration { label in
                        label
                            .background(VeloraRedesign.ctaGradient, in: Capsule())
                            .overlay(Capsule().strokeBorder(VeloraRedesign.glassRim, lineWidth: 1))
                            .shadow(color: VeloraRedesign.shadowRose.opacity(0.42), radius: 30, x: 0, y: 16)
                    }
            }
            .nativeProminentGlassButton(tint: VeloraRedesign.rose, legacy: VeloraPressButtonStyle())
            Button { onNavigate(.voiceCall) } label: {
                VeloraHeaderIcon(symbol: "phone")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Call")
        }
    }

    private var mediaPanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 12) {
                // Pure info card — NOT tappable. Photos are generated inside
                // chat (owner rule: no separate generation page); this panel
                // only explains the cost. No balance number, no buttons, no
                // "last generated" image (all removed 2026-07-19).
                HStack(spacing: 12) {
                    Image(systemName: "photo.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(VeloraPalette.primary.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Photos")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        if runtime.tier == .pro {
                            Text("HD photos · \(IAPProductCatalog.premiumImageCost) Energy each")
                                .font(.system(size: 11))
                                .foregroundStyle(VeloraPalette.muted)
                        } else {
                            Text("1 free preview · upgrade to Pro for HD")
                                .font(.system(size: 11))
                                .foregroundStyle(VeloraPalette.muted)
                        }
                    }
                    Spacer()
                }

                Text("Ask \(companion.callName) for a photo in chat to generate one.")
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted.opacity(0.85))

                // Memory center entry — lived in global Settings before,
                // but memories belong to one companion (owner 2026-07-17).
                Button {
                    onNavigate(.memory)
                } label: {
                    GlassPanel {
                        HStack(spacing: 12) {
                            Image(systemName: "book.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(VeloraPalette.green, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Memories")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text("What \(companion.callName) remembers about you")
                                    .font(.system(size: 11))
                                    .foregroundStyle(VeloraPalette.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(VeloraPalette.muted)
                        }
                        .padding(16)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
    }

    private var proactivePanel: some View {
        Group {
            if proactive.isLegacy {
                legacyProactivePanel
            } else if let preferences = proactive.preferences {
                currentProactivePanel(preferences)
            } else if proactive.hasError {
                Button("Retry proactive settings") { Task { await proactive.refresh() } }
            }
        }
    }

    private func currentProactivePanel(_ preferences: ProactivePreferences) -> some View {
        let isSelected = preferences.companionID == companion.id
        let enabled = preferences.isEnabled(for: companion.id)
        let hasChatted = isSelected || runtime.hasTextChatHistory(for: companion)
        return GlassPanel {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Proactive Messages", isOn: Binding(get: { enabled }, set: { on in
                    guard let account = proactive.account else { return }
                    Task {
                        let action: ProactivePreferenceAction = on ? .enable(companion.proactiveProfile) : .disableRole(companion.id)
                        if await proactive.save(action, expectedAccount: account), on, !preferences.supportsMultipleCompanions {
                            await PushNotificationManager.shared.prepareRemoteNotifications(requestPermission: true)
                        }
                    }
                }))
                .font(.system(size: 14, weight: .semibold))
                .tint(VeloraPalette.primary)
                .disabled(proactive.isSaving || (!enabled && (!preferences.eligible || !hasChatted)))
                if !preferences.eligible {
                    Text("Proactive messages are available with Pro, including the trial.")
                } else if !hasChatted && !enabled {
                    Text("Chat with this companion first to let them reach out.")
                } else if enabled && !preferences.masterIsOn {
                    Text("Proactive messages are paused in Notifications.")
                }
                if enabled && preferences.masterIsOn {
                    ProactiveAlertOptIn(companionID: companion.id)
                } else if proactive.hasError {
                    ProactiveDeliveryStatus(showSuccess: false)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.white)
            .padding(16)
        }
    }

    private var legacyProactivePanel: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(VeloraPalette.cyan)
                            Text("Proactive Messages")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        Text("\(companion.callName) will reach out on their own")
                            .font(.system(size: 11))
                            .foregroundStyle(VeloraPalette.muted)
                    }
                    Spacer()
                    Toggle("", isOn: legacyProactiveBinding)
                        .labelsHidden()
                        .tint(VeloraPalette.primary)
                }
            }
            .padding(16)
            .animation(.easeInOut(duration: 0.25), value: proactiveEnabled)
        }
    }

    private var legacyProactiveBinding: Binding<Bool> {
        Binding(get: { proactiveEnabled }, set: { enabled in
            proactiveEnabled = enabled
            ProactiveSettingsStore.setEnabled(enabled, for: companion.id)
            if enabled {
                VeloraAnalytics.proactiveEnabled(companionId: companion.id, style: "balanced")
            } else {
                VeloraAnalytics.proactiveDisabled(companionId: companion.id)
            }
            Task {
                await PushNotificationManager.shared.setProactiveEnabled(enabled, companionId: companion.id)
            }
        })
    }

    /// Visibility is a first-class control on every user-created character:
    /// a Private | Public sliding switch (owner design 2026-07-19), with the
    /// current state also badged under the name in the portrait.
    private var visibilityPanel: some View {
        GlassPanel {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Visibility")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(visibilityDetail)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                }
                Spacer()
                VisibilitySwitch(
                    isPublicSide: isOnPublicSide,
                    isBusy: isSwitchingVisibility
                ) { wantsPublic in
                    guard wantsPublic != isOnPublicSide, !isSwitchingVisibility else { return }
                    if wantsPublic {
                        publicationPrompt = PublicationPrompt(companionID: companion.id)
                    } else {
                        isSwitchingVisibility = true
                        Task {
                            defer { isSwitchingVisibility = false }
                            await runtime.unpublishCompanion(companion)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    /// pendingReview counts as the public side — the character is on its way
    /// into the pool and the switch's withdraw direction takes it back.
    private var isOnPublicSide: Bool {
        switch companion.publishState {
        case .published, .pendingReview: return true
        case .privateOnly, .rejected: return false
        }
    }

    private var visibilityIcon: String {
        switch companion.publishState {
        case .privateOnly: return "lock.fill"
        case .pendingReview: return "clock.fill"
        case .published: return "globe"
        case .rejected: return "exclamationmark.triangle.fill"
        }
    }

    // No review gate (owner 2026-07-19) — a legacy pendingReview state
    // simply presents as PUBLIC.
    private var visibilityChipLabel: String {
        switch companion.publishState {
        case .privateOnly: return String(localized: "PRIVATE")
        case .pendingReview, .published: return String(localized: "PUBLIC")
        case .rejected: return String(localized: "REJECTED")
        }
    }

    private var visibilityDetail: String {
        switch companion.publishState {
        case .privateOnly: return String(localized: "Make her public and everyone can chat with her.")
        case .pendingReview, .published: return String(localized: "Going private removes her from the pool; people already chatting keep her.")
        case .rejected: return String(localized: "Edit her and submit again.")
        }
    }

    private var premiumPrompt: some View {
        HStack(spacing: 12) {
            Image(systemName: "crown.fill")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(VeloraPalette.premiumGradient, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text("Unlock \(companion.callName)")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Premium companion — Inferno plan required")
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted)
            }
            Spacer()
            Button { onNavigate(.paywall) } label: {
                Text("Upgrade")
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(VeloraPalette.premiumGradient, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(LinearGradient(colors: [VeloraPalette.primary.opacity(0.15), VeloraPalette.violet.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(VeloraPalette.primary.opacity(0.25)))
    }
}

private struct PublicCompanionMarketScreen: View {
    let runtime: VeloraRuntimeState
    let onBack: () -> Void
    let onSelect: (CompanionProfile) -> Void

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 16) {
                FigmaBackHeader(
                    title: "Creator Market",
                    subtitle: runtime.isLoadingPublicCompanions ? "Loading public companions" : "\(runtime.marketCompanions.count) public companions",
                    systemImage: "globe",
                    onBack: onBack
                )

                GlassPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Public companions")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("Creator characters are ranked by usage, likes, and safety signals. Reports can hide unsafe user-created characters.")
                            .font(.system(size: 12))
                            .foregroundStyle(VeloraPalette.muted)
                            .lineSpacing(3)
                    }
                    .padding(16)
                }
                .padding(.horizontal, 16)

                if runtime.marketCompanions.isEmpty && !runtime.isLoadingPublicCompanions {
                    GlassPanel {
                        VStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 28, weight: .medium))
                                .foregroundStyle(VeloraPalette.primary)
                            Text("No community companions yet")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("Submit a private character for review to start the market.")
                                .font(.system(size: 12))
                                .foregroundStyle(VeloraPalette.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    }
                    .padding(.horizontal, 16)
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(runtime.marketCompanions) { companion in
                            Button {
                                onSelect(runtime.catalogSnapshot == nil ? companion.asProfile : companion.catalogProfile())
                            } label: {
                                PublicCompanionCard(
                                    companion: companion,
                                    onReport: {
                                        Task { await runtime.reportPublicCompanion(companion) }
                                    },
                                    onBlock: {
                                        Task { await runtime.blockPublicCreator(companion) }
                                    }
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                if let cursor = runtime.nextPublicCursor, !runtime.isLoadingPublicCompanions {
                    PublicFeedAutoLoader(cursor: cursor, failed: runtime.publicPagingFailed) { cursor in
                        await runtime.loadNextPublicPage(cursor)
                    }
                }

                if let status = runtime.statusMessage {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .task {
            await runtime.loadPublicCompanions()
        }
    }
}

private struct PublicCompanionCard: View {
    @Environment(\.catalogAvatarFiles) private var catalogAvatarFiles
    let companion: PublicCompanionDTO
    let onReport: () -> Void
    let onBlock: () -> Void

    var body: some View {
        GlassPanel {
            HStack(spacing: 12) {
                ZStack {
                    LinearGradient(
                        colors: [VeloraPalette.primary.opacity(0.55), VeloraPalette.violet.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if catalogAvatarFiles["pub-\(companion.id)"] != nil {
                        CompanionImage(companion: companion.catalogProfile())
                    } else if let url = URL(string: companion.avatarURL), !companion.avatarURL.isEmpty {
                        AsyncImage(url: url) { phase in
                            if case .success(let image) = phase {
                                image.resizable().scaledToFill()
                            } else {
                                Text(String(companion.name.prefix(1)))
                                    .font(.system(size: 24, weight: .bold, design: .serif))
                                    .foregroundStyle(.white)
                            }
                        }
                    } else {
                        Text(String(companion.name.prefix(1)))
                            .font(.system(size: 24, weight: .bold, design: .serif))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 72, height: 92)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.10)))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("\(companion.name), \(companion.age)")
                            .font(.system(size: 15, weight: .bold, design: .serif))
                            .foregroundStyle(.white)
                        if companion.isOfficial {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(VeloraPalette.cyan)
                        }
                    }
                    Text(veloraContentLocalized(companion.subtitle))
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        ForEach(companion.tags.prefix(3), id: \.self) { tag in
                            Text(veloraContentLocalized(tag))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.78))
                                .padding(.horizontal, 7)
                                .frame(height: 20)
                                .background(Color.black.opacity(0.45), in: Capsule())
                        }
                    }
                    Text("by \(companion.creatorDisplayName) · \(companion.usageCount) uses · \(companion.reportCount) reports")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.42))
                        .lineLimit(1)
                }
                Spacer()
                Menu {
                    Button(action: onReport) {
                        Label("Report", systemImage: "flag")
                    }
                    Button(role: .destructive, action: onBlock) {
                        Label("Block Creator", systemImage: "person.crop.circle.badge.xmark")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(VeloraPalette.muted)
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.06), in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
            }
            .padding(12)
        }
    }
}

/// Batch 3 adjustment: real-photo face-lock upload is OFF for the
/// first release — a checkbox can only record a declaration, it cannot
/// verify the person in the photo consented. All upload entry points
/// are hidden while this is false; the generation/contract code stays
/// in place (unreachable) so re-enabling later is a flag flip plus
/// restoring the authorization row.
private enum VeloraFeatureFlags {
    static let faceLockUploadEnabled = false
}

/// Batch 3 face-lock authorization: uploading a real photo and
/// generating with its face requires an explicit affirmation first —
/// own photo or authorized use only, no celebrities, no minors.
/// Upload pickers stay disabled until this is checked.
private struct FaceLockAuthorizationRow: View {
    @Binding var authorized: Bool

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            Toggle(isOn: $authorized) {
                authorizationText
            }
            .toggleStyle(.switch)
            .tint(VeloraRedesign.rose)
        } else {
            Button {
                authorized.toggle()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: authorized ? "checkmark.square.fill" : "square")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(authorized ? VeloraRedesign.rose : VeloraRedesign.textMuted)
                    authorizationText
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(authorized ? [.isButton, .isSelected] : .isButton)
        }
    }

    private var authorizationText: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(String(localized: "Photo authorization"))
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(VeloraRedesign.text)
            Text(String(localized: "I confirm this is my own photo, or a photo I am authorized to use. I will not upload photos of celebrities or anyone under 18."))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(VeloraRedesign.textSecondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CreateCompanionScreen: View {
    let runtime: VeloraRuntimeState
    let onBack: () -> Void
    let onSave: (CompanionProfileDraft, PublicationAcceptance?) -> Void
    @State private var publicationPrompt: PublicationPrompt?

    @Environment(\.dependencyContainer) private var dependencies

    @State private var step: CreationStep = .archetype
    @State private var autoAdvanceTask: Task<Void, Never>?
    @State private var name = ""
    @State private var archetype = "Girl Next Door"
    @State private var visualStyle = "Photoreal"
    @State private var genderIdentity = "Female"
    @State private var heritage = "White"
    // Owner rule 2026-07-19: every step's default = its FIRST option —
    // except Age (batch 3): the default is 22-27, not the youngest band.
    @State private var ageRange = "22-27"
    @State private var bodyType = "Slim"
    @State private var selectedVibeTags: Set<String> = ["Confident & Bossy"]
    @State private var relationshipDynamic = "Secret Romance"
    @State private var spiceLevel = "Innocent"
    @State private var voiceLabel = "Lily"
    @State private var role = "Writer"
    @State private var fantasyOrigin = "Human"
    // Batch 3 adjustment: private by default (matches the copy);
    // publishing is an active choice in the Visibility step.
    @State private var visibility = "Private"
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedAvatarImage: UIImage?
    @State private var faceLockAuthorized = false
    /// The uploaded photo's saved avatarSource, kept while a face-locked
    /// generation overwrites `avatarSource` — X on the generated image
    /// falls back to this instead of blank.
    @State private var uploadedAvatarSource: CompanionAvatarSource?
    @State private var avatarSource: CompanionAvatarSource = .bundledAsset(name: "avatar_placeholder")
    /// Stable server asset ID of the generated candidate currently in
    /// `avatarSource`; saved onto the profile at creation. Cleared
    /// whenever the avatar stops being that generated candidate.
    @State private var avatarReferenceAssetID: String?
    @State private var avatarStatus: String?
    @State private var backstory = ""
    @State private var greeting = ""
    @State private var exampleLine = ""
    @State private var customArchetypeText = ""
    @State private var showingCustomArchetypeInput = false
    @State private var customStepText = ""
    @State private var customStepTarget: CreationStep?
    @State private var customStepError: String?
    @State private var nameSuggestions: [String] = []
    @State private var avatarCandidates: [CompanionAvatarCandidate] = []
    @State private var isGeneratingNames = false
    @State private var isGeneratingAvatars = false
    @State private var nameGenerationError: String?
    @State private var avatarGenerationError: AvatarGenerationFailure?
    @State private var avatarRegenerateCount = 0
    @State private var isRevealingAvatars = false
    @State private var loadingPulseOpacity: Double = 0.32
    @State private var isViewingAvatarFullscreen = false
    @State private var storeDestination: StoreDestination?
    @FocusState private var isNameFieldFocused: Bool

    private enum StoreDestination: String, Identifiable {
        case plans, energy

        var id: Self { self }
    }

    private enum AvatarGenerationFailure {
        case insufficientEnergy
        case retry(String)
    }

    private var hasViewableAvatar: Bool {
        selectedAvatarImage != nil || avatarCandidates.first != nil
    }

    var body: some View {
        ZStack {
            // Ambient base (Midnight Rose, same as Companions home / Chats):
            // deep purple-black gradient + fixed top violet light + mid wash.
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    topControls
                    // Visual-only progress (derived from step, no state/logic).
                    progressBar
                    VStack(alignment: .leading, spacing: 6) {
                        wizardTitle
                        if let subtitle = step.subtitle {
                            Text(subtitle)
                                .font(VeloraRedesign.sans(13.5, .regular))
                                .foregroundStyle(VeloraRedesign.textSecondary)
                                .lineSpacing(13.5 * 0.65)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 18)

                    stepContent
                        .padding(.horizontal, 18)

                    VStack(spacing: 12) {
                        bottomAction
                        Text(bottomHint)
                            .font(VeloraRedesign.sans(11.5, .bold))
                            .foregroundStyle(VeloraRedesign.textMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 18)
                }
                .padding(.top, 8)
                .padding(.bottom, 104)
            }
            .id(step)
        }
        .swipeBack(action: goBack)
        .onChange(of: selectedPhotoItem) { _, item in
            Task { await loadAvatar(from: item) }
        }
        .publicationConsent($publicationPrompt) { acceptance in
            guard visibility == "Public" else { return }
            save(acceptance: acceptance)
        }
        .sheet(isPresented: $showingCustomArchetypeInput) {
            CustomInputSheet(
                title: String(localized: "Custom Archetype"),
                subtitle: String(localized: "Name the role type you want."),
                placeholder: String(localized: "Enter archetype"),
                text: $customArchetypeText,
                onDone: {
                    commitCustomArchetype()
                    showingCustomArchetypeInput = false
                },
                onCancel: {
                    customArchetypeText = ""
                    showingCustomArchetypeInput = false
                }
            )
        }
        .sheet(isPresented: Binding(
            get: { customStepTarget != nil },
            set: { if !$0 { customStepTarget = nil } }
        )) {
            CustomInputSheet(
                title: customStepAlertTitle,
                subtitle: String(localized: "Describe it in a few words."),
                placeholder: String(localized: "Type your own"),
                text: $customStepText,
                errorText: customStepError,
                onDone: { commitCustomStep() },
                onCancel: {
                    customStepText = ""
                    customStepError = nil
                    customStepTarget = nil
                }
            )
        }
        .fullScreenCover(isPresented: $isViewingAvatarFullscreen) {
            avatarFullscreenViewer
        }
        .fullScreenCover(item: $storeDestination) { destination in
            switch destination {
            case .plans:
                PaywallScreen(runtime: runtime, onClose: { storeDestination = nil }, onTopUp: { storeDestination = .energy })
            case .energy:
                CreditsStoreScreen(runtime: runtime, onBack: { storeDestination = nil })
            }
        }
        .dismissKeyboardOnTap()
    }

    private var avatarFullscreenViewer: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .onTapGesture {
                    isViewingAvatarFullscreen = false
                }

            ZoomableAvatarImage {
                // Same priority as the avatar box: the generated result on
                // top, the uploaded photo beneath it.
                if let candidate = avatarCandidates.first {
                    AvatarCandidatePreview(urlString: candidate.urlString)
                } else if let selectedAvatarImage {
                    Image(uiImage: selectedAvatarImage)
                        .resizable()
                        .scaledToFit()
                }
            }
            .padding(20)

            VStack {
                HStack {
                    Spacer()
                    Button {
                        isViewingAvatarFullscreen = false
                    } label: {
                        VeloraHeaderIcon(symbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                Spacer()
            }
            .padding(20)
        }
    }

    private var topControls: some View {
        HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Create")
                    .font(VeloraRedesign.display(25, .semibold))
                    .tracking(1.5)
                    .foregroundStyle(VeloraRedesign.text)
                    .accessibilityAddTraits(.isHeader)
                Text("Design her, one choice at a time.")
                    .font(VeloraRedesign.sans(11.5, .medium))
                    .foregroundStyle(VeloraRedesign.textSecondary)
            }
            Spacer()
            VeloraEnergyPill(isPro: runtime.tier == .pro && !runtime.isTrialPro, balance: runtime.coinBalance) { destination in
                storeDestination = destination == .paywall ? .plans : .energy
            }
            Button(action: onBack) {
                VeloraHeaderIcon(symbol: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 20)
    }

    // Big title follows the system language: `step.title` is already
    // localized via String(localized:) (see CreationStep.title), so the
    // title reads Chinese on a Chinese system and English on an English
    // one — never hardcoded to a single language.
    private var wizardTitle: some View {
        Text(step.title)
        .font(VeloraRedesign.display(36, .semibold))
        .foregroundStyle(VeloraRedesign.text)
        .minimumScaleFactor(0.70)
        .lineLimit(1)
        .accessibilityAddTraits(.isHeader)
    }

    /// Visual-only progress (derived from `step`, no state/logic):
    /// "STEP n OF 15", 7pt track, gold→rose→violet fill
    /// with top gloss and rose glow (checklist §4.1).
    private static let progressFillGradient = LinearGradient(
        colors: [Color(hex: 0xF6D9A8), Color(hex: 0xEF9DBD), Color(hex: 0xC792E8)],
        startPoint: .leading, endPoint: .trailing
    )

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("STEP \(step.rawValue + 1) OF \(CreationStep.allCases.count)")
                    .font(VeloraRedesign.sans(12, .bold))
                    .tracking(1.2)
                    .foregroundStyle(VeloraRedesign.textMuted)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.black.opacity(0.32))
                    Capsule()
                        .fill(Self.progressFillGradient)
                        .frame(width: proxy.size.width * progressFraction)
                        .overlay(Capsule().fill(VeloraRedesign.topGloss))
                        .shadow(color: Color(hex: 0xEF9DBD).opacity(0.6), radius: 6, x: 0, y: 0)
                }
            }
            .frame(height: 7)
        }
        .padding(.horizontal, 20)
    }

    private var progressFraction: Double {
        Double(step.rawValue + 1) / Double(CreationStep.allCases.count)
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .archetype:
            optionSections([
                OptionSection(title: nil, options: [
                    CreationOption("Femme Fatale", "💋", "Dangerous, elegant, always in control"),
                    CreationOption("Ice Queen", "❄️", "Cold at first. Thaws for one person"),
                    CreationOption("Girl Next Door", "👤", "Warm, familiar, easy to fall for"),
                    CreationOption("Dominant Boss", "👑", "She leads. You follow"),
                    CreationOption("Shy Nerd", "📚", "Quiet, bookish, secretly bold"),
                    CreationOption("Rebel", "🖤"),
                    CreationOption("Golden Retriever Boyfriend", "☀️"),
                    CreationOption("Bad Boy", "🔥"),
                    CreationOption("Elegant Stranger", "🥂"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: archetype) { value in
                selectArchetype(value)
            }
        case .visualStyle:
            optionSections([
                OptionSection(title: "Style", options: [
                    CreationOption("Photoreal", "📷", "Realistic cinematic companion."),
                    CreationOption("3D Cinematic", "🎬"),
                    CreationOption("Anime", "🎀"),
                    CreationOption("Comic", "💥"),
                    CreationOption("Fantasy", "🪄"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: visualStyle) { value in
                selectCustomOrApply(value, for: .visualStyle) { visualStyle = $0 }
            }
        case .genderIdentity:
            optionSections([
                OptionSection(title: "Identity", options: [
                    CreationOption("Female", "♀️", "Feminine presentation."),
                    CreationOption("Male", "♂️"),
                    CreationOption("Non-binary", "⚧"),
                    CreationOption("Trans Femme", "🏳️‍⚧️"),
                    CreationOption("Trans Masc", "🏳️‍⚧️"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: genderIdentity) { value in
                selectCustomOrApply(value, for: .genderIdentity) { genderIdentity = $0 }
            }
        case .heritage:
            optionSections([
                OptionSection(title: "Heritage", options: [
                    CreationOption("White", "🤍", "European features."),
                    CreationOption("East Asian", "🌸"),
                    CreationOption("Black", "🖤"),
                    CreationOption("Latina", "💃"),
                    CreationOption("South Asian", "🪷"),
                    CreationOption("Middle Eastern", "🌙"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: heritage) { value in
                selectCustomOrApply(value, for: .heritage) { heritage = $0 }
            }
        case .ageRange:
            optionSections([
                OptionSection(title: "Age range", options: [
                    CreationOption("18-21", "🌙"),
                    CreationOption("22-27", "🕯️", "Mature young adult."),
                    CreationOption("28-35", "🌹"),
                    CreationOption("36-45", "🍷"),
                    CreationOption("45+", "🖋️"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: ageRange) { value in
                selectCustomOrApply(value, for: .ageRange) { ageRange = $0 }
            }
        case .bodyType:
            // Wording stays descriptive, not sexualised. Body copy is the
            // most scrutinised category in review.
            optionSections([
                OptionSection(title: "Build", options: [
                    CreationOption("Petite", "🌱", "Small frame, delicate."),
                    CreationOption("Slim", "🌾", "Lean and slender."),
                    CreationOption("Athletic", "🏃‍♀️", "Toned and strong."),
                    CreationOption("Curvy", "🍑", "Soft curves, defined waist."),
                    CreationOption("Pear", "🍐", "Fuller hips, narrow waist."),
                    CreationOption("Hourglass", "⏳", "Balanced, cinched waist."),
                    CreationOption("Full-figured", "🌺", "Soft and voluptuous."),
                    CreationOption("Tall & Lean", "🦢", "Long limbs, willowy."),
                    CreationOption("Custom", "✨")
                ])
            ], selected: bodyType) { value in
                selectCustomOrApply(value, for: .bodyType) { bodyType = $0 }
            }
        case .vibeTags:
            vibeSection(options: [
                    CreationOption("Confident & Bossy", "💼"),
                    CreationOption("Shy & Sweet", "🌸"),
                    CreationOption("Bratty", "😏"),
                    CreationOption("Cold but Caring", "🧊"),
                    CreationOption("Clingy", "🫶"),
                    CreationOption("Dominant", "👑"),
                    CreationOption("Switch", "🔁"),
                    CreationOption("Sarcastic", "💬"),
                    CreationOption("Touch-Starved", "🤍"),
                    CreationOption("Nurturing", "🕊️"),
                    CreationOption("Chaotic Wild Card", "⚡️"),
                    CreationOption("Custom", "✨")
                ]
            )
        case .relationshipDynamic:
            optionSections([
                OptionSection(title: "Dynamic", options: [
                    CreationOption("Secret Romance", "🤫", "Private tension, hidden warmth."),
                    CreationOption("Girlfriend Experience", "💕"),
                    CreationOption("Slow Burn", "🕯️"),
                    CreationOption("Friends to Lovers", "🌙"),
                    CreationOption("Possessive Partner", "💗"),
                    CreationOption("Comfort & Cuddles", "🧸"),
                    CreationOption("Messy Chemistry", "⚡️"),
                    CreationOption("Soulmate", "💍"),
                    CreationOption("Rival Crush", "🔥"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: relationshipDynamic) { value in
                selectCustomOrApply(value, for: .relationshipDynamic) { relationshipDynamic = $0 }
            }
        case .spiceLevel:
            optionSections([
                OptionSection(title: "Level", options: [
                    CreationOption("Innocent", "🕊️", "Pure and wholesome, no spice."),
                    CreationOption("Sweet", "🌸"),
                    CreationOption("Flirty", "😏", "Romantic tension, still tasteful."),
                    CreationOption("Spicy", "🌶️"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: spiceLevel) { value in
                selectCustomOrApply(value, for: .spiceLevel) { spiceLevel = $0 }
            }
        case .voice:
            voiceSelectionSection
        case .role:
            optionSections([
                OptionSection(title: "Real-world", options: [
                    CreationOption("Writer", "✒️", "Lives through words and secrets."),
                    CreationOption("CEO", "💼"),
                    CreationOption("Rockstar", "🎸"),
                    CreationOption("Tattoo Artist", "🖋️"),
                    CreationOption("Yoga Instructor", "🧘"),
                    CreationOption("Bartender", "🍸"),
                    CreationOption("Personal Trainer", "🏋️"),
                    CreationOption("Detective", "🕵️"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: role) { value in
                selectCustomOrApply(value, for: .role) { role = $0 }
            }
        case .fantasyOrigin:
            optionSections([
                OptionSection(title: "Origin", options: [
                    CreationOption("Human", "👤", "Grounded human setting."),
                    CreationOption("Vampire", "🧛"),
                    CreationOption("Elf", "🧝"),
                    CreationOption("Witch", "🪄"),
                    CreationOption("Android Body", "🤖"),
                    CreationOption("Digital AI", "🧬"),
                    CreationOption("Space Royalty", "🪐"),
                    CreationOption("Custom", "✨")
                ])
            ], selected: fantasyOrigin) { value in
                selectCustomOrApply(value, for: .fantasyOrigin) { fantasyOrigin = $0 }
            }
        case .visibility:
            // Private listed first and preselected (batch 3 adjustment):
            // a new companion stays private unless the creator actively
            // chooses Public, which is what sends her to public review.
            optionSections([
                OptionSection(title: "Visibility", options: [
                    CreationOption("Private", "🔐", "Only saved for you."),
                    CreationOption("Public", "🌐", "Share her with the world.")
                ])
            ], selected: visibility) { value in
                visibility = value
                scheduleAutoAdvance()
            }
        case .advanced:
            advancedSection
        case .profile:
            profileStep
        }
    }

    @State private var playingVoiceSample: String?

    private var voiceSelectionSection: some View {
        let females = VeloraTTSService.presetsForGender(.female)
        let males = VeloraTTSService.presetsForGender(.male)

        return VStack(alignment: .leading, spacing: 22) {
            voiceGrid(title: "Female", presets: females)
            voiceGrid(title: "Male", presets: males)
        }
    }

    private func voiceGrid(title: LocalizedStringKey, presets: [VeloraTTSService.VoicePreset]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(VeloraRedesign.display(23, .semibold))
                .foregroundStyle(VeloraRedesign.text)
            VStack(spacing: 11) {
                ForEach(presets) { preset in
                    VoicePresetRow(
                        preset: preset,
                        isSelected: voiceLabel == preset.name,
                        isPlaying: playingVoiceSample == preset.sampleFile,
                        onSelect: {
                            voiceLabel = preset.name
                            scheduleAutoAdvance()
                        },
                        onTogglePlay: {
                            if playingVoiceSample == preset.sampleFile {
                                dependencies.ttsService.stop()
                                playingVoiceSample = nil
                            } else {
                                dependencies.ttsService.playSample(preset.sampleFile)
                                playingVoiceSample = preset.sampleFile
                            }
                        }
                    )
                }
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(VeloraRedesign.text)
            TextField(placeholder, text: text)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(VeloraRedesign.text)
                .tint(VeloraRedesign.rose)
                .padding(.horizontal, 18)
                .frame(height: 60)
                .veloraGlass(in: RoundedRectangle(cornerRadius: 22))
        }
    }

    private func multilineField(_ label: String, text: Binding<String>, placeholder: String, footnote: String? = nil, minHeight: CGFloat = 112) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(VeloraRedesign.text)
            ZStack(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                }
                TextEditor(text: text)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(VeloraRedesign.text)
                    .tint(VeloraRedesign.rose)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
            }
            .frame(minHeight: minHeight)
            .veloraGlass(in: RoundedRectangle(cornerRadius: 22))

            if let footnote {
                Text(footnote)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(VeloraRedesign.textSecondary)
            }
        }
    }

    /// The "Advanced" title itself lives in the top bar for this step (see topControls),
    /// so this only needs the subtitle plus the three fields — no accordion, always visible.
    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Optional — make her truly yours")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(VeloraRedesign.textSecondary)

            // These reach the UI as String parameters (`Text(label)` etc.),
            // which render verbatim — String(localized:) at the call site is
            // what actually routes them through the catalog.
            multilineField(
                String(localized: "Backstory"),
                text: $backstory,
                placeholder: String(localized: "Tell her story..."),
                footnote: String(localized: "1-3 sentences is enough."),
                minHeight: 84
            )
            multilineField(
                String(localized: "Greeting"),
                text: $greeting,
                placeholder: defaultGreeting,
                footnote: String(localized: "Auto-generated from Archetype + Dynamic. You can edit it."),
                minHeight: 84
            )
            multilineField(
                String(localized: "Example Line"),
                text: $exampleLine,
                placeholder: String(localized: "She always says, \"Don't keep me waiting too long.\""),
                footnote: String(localized: "A catchphrase or speaking habit to calibrate her tone."),
                minHeight: 84
            )
        }
        .padding(16)
        .veloraGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: VeloraRedesign.shadowViolet.opacity(0.35), radius: 16, x: 0, y: 6)
    }

    private var profileStep: some View {
        VStack(spacing: 16) {
            avatarGenerationSection
            nameSuggestionSection
            finishSummary
        }
    }

    private var finishSummary: some View {
        VStack(spacing: 0) {
            ForEach(CreationStep.allCases.dropLast(), id: \.self) { item in
                if item != .archetype {
                    Rectangle()
                        .fill(VeloraRedesign.border)
                        .frame(height: 1)
                        .padding(.leading, 16)
                        .accessibilityHidden(true)
                }
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) { step = item }
                } label: {
                    HStack(spacing: 10) {
                        Text(item.title)
                            .font(VeloraRedesign.sans(11, .heavy))
                            .tracking(0.88)
                            .textCase(.uppercase)
                            .foregroundStyle(VeloraRedesign.textMuted)
                            .frame(width: 96, alignment: .leading)
                        Text(summaryValue(for: item))
                            .font(VeloraRedesign.sans(13.5, .bold))
                            .foregroundStyle(VeloraRedesign.text)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeloraRedesign.textMuted)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(VeloraPressButtonStyle())
            }
        }
        .veloraPanel(in: RoundedRectangle(cornerRadius: 24, style: .continuous),
                     top: VeloraRedesign.card, bottom: VeloraRedesign.card)
    }

    private func summaryValue(for item: CreationStep) -> String {
        switch item {
        case .archetype: return veloraContentLocalized(archetype)
        case .visualStyle: return veloraContentLocalized(visualStyle)
        case .genderIdentity: return veloraContentLocalized(genderIdentity)
        case .heritage: return veloraContentLocalized(heritage)
        case .ageRange: return veloraContentLocalized(ageRange)
        case .bodyType: return veloraContentLocalized(bodyType)
        case .vibeTags: return selectedVibeTags.sorted().map { veloraContentLocalized($0) }.joined(separator: " · ")
        case .relationshipDynamic: return veloraContentLocalized(relationshipDynamic)
        case .spiceLevel: return veloraContentLocalized(spiceLevel)
        case .voice: return voiceLabel
        case .role: return veloraContentLocalized(role)
        case .fantasyOrigin: return veloraContentLocalized(fantasyOrigin)
        case .visibility: return veloraContentLocalized(visibility)
        case .advanced: return String(localized: "Review")
        case .profile: return name
        }
    }

    private var avatarGenerationSection: some View {
        VStack(spacing: 10) {
            // Priority: generated result on top, uploaded photo beneath it,
            // blank last — X peels one layer at a time (generated → photo →
            // blank), matching the owner's three generation rules.
            ZStack {
                if isGeneratingAvatars {
                    avatarLoadingStack
                } else if let avatarGenerationError {
                    generationErrorRow(avatarGenerationError)
                } else if let candidate = avatarCandidates.first {
                    AvatarCandidatePreview(urlString: candidate.urlString)
                        .blur(radius: isRevealingAvatars ? 16 : 0)
                        .opacity(isRevealingAvatars ? 0.35 : 1)
                        .saturation(isRevealingAvatars ? 0.4 : 1)
                } else if let selectedAvatarImage {
                    Image(uiImage: selectedAvatarImage)
                        .resizable()
                        .scaledToFit()
                } else {
                    Color.white.opacity(0.08)
                }
            }
            // Fixed box regardless of screen; any image spec (mock, generated, uploaded)
            // is scaled to fit inside without cropping — never occupies more than this.
            .frame(width: avatarBoxSize.width, height: avatarBoxSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .stroke(VeloraRedesign.glassRim, lineWidth: 1)
            )
            .overlay(alignment: .bottomLeading) {
                // Finish hero caption (checklist §4.7): name + the three
                // defining picks over the portrait, real values only.
                // Hidden while generating or on error; hit-testing stays
                // off so the fullscreen tap and the X button keep working.
                if hasViewableAvatar, !isGeneratingAvatars, avatarGenerationError == nil {
                    ZStack(alignment: .bottomLeading) {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.4),
                                .init(color: Color(hex: 0x0C0410).opacity(0.88), location: 1.0)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            Text(finishHeroName)
                                .font(VeloraRedesign.display(34, .semibold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.55), radius: 12, x: 0, y: 4)
                            Text("\(archetype) · \(relationshipDynamic) · \(spiceLevel)")
                                .font(VeloraRedesign.sans(12.5, .bold))
                                .foregroundStyle(Color(hex: 0xFFD9E6))
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 15)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !isGeneratingAvatars, avatarCandidates.first != nil || selectedAvatarImage != nil {
                    Button(action: clearTopAvatarLayer) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.black.opacity(0.55), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                }
            }
            .shadow(color: VeloraRedesign.shadowViolet.opacity(0.45), radius: 18, y: 10)
            .onTapGesture {
                guard hasViewableAvatar else { return }
                isViewingAvatarFullscreen = true
            }

            if let avatarStatus, avatarGenerationError == nil, !isGeneratingAvatars {
                Text(avatarStatus)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VeloraRedesign.textSecondary)
            }

            if VeloraFeatureFlags.faceLockUploadEnabled {
                FaceLockAuthorizationRow(authorized: $faceLockAuthorized)
            }

            HStack(spacing: 10) {
                if VeloraFeatureFlags.faceLockUploadEnabled {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Label("Upload Photo", systemImage: "photo")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(VeloraRedesign.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .veloraGlass(in: Capsule())
                }
                .buttonStyle(VeloraPressButtonStyle())
                .disabled(!faceLockAuthorized)
                .opacity(faceLockAuthorized ? 1 : 0.45)
                }

                Button {
                    Task { await generateAvatars(regenerate: true) }
                } label: {
                    Label("Regenerate", systemImage: "sparkles")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(VeloraRedesign.ctaText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .legacyButtonDecoration { label in
                            label
                                .background(VeloraRedesign.ctaGradient, in: Capsule())
                                .overlay(Capsule().stroke(VeloraRedesign.glassRim, lineWidth: 1))
                                .shadow(color: VeloraRedesign.shadowRose.opacity(0.45), radius: 10, x: 0, y: 4)
                        }
                }
                .nativeProminentGlassButton(tint: VeloraRedesign.rose, legacy: VeloraPressButtonStyle())
                .disabled(isGeneratingAvatars)
            }
        }
        .padding(14)
        .veloraGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: VeloraRedesign.shadowViolet.opacity(0.35), radius: 16, x: 0, y: 6)
    }

    /// Fixed display box for the avatar area — locked regardless of screen size or the
    /// generated image's own resolution/aspect ratio; content is scaled to fit inside it.
    private var avatarBoxSize: CGSize {
        CGSize(width: UIScreen.main.bounds.width - 64, height: UIScreen.main.bounds.height * 0.5)
    }

    /// Name over the Finish portrait (checklist §4.7); falls back to a
    /// neutral label while the generated name is still loading.
    private var finishHeroName: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Your companion" : clean
    }

    private var avatarLoadingStack: some View {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
            .fill(VeloraRedesign.glass)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                VStack(spacing: 12) {
                    Circle()
                        .fill(VeloraRedesign.rose.opacity(loadingPulseOpacity))
                        .frame(width: 46, height: 46)
                    Text("Generating your companion's photo…")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(VeloraRedesign.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                }
            }
            .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: loadingPulseOpacity)
            .onAppear { loadingPulseOpacity = 0.8 }
    }

    private var nameSuggestionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Name")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(VeloraRedesign.text)

                if isGeneratingNames {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.7)
                } else if let nameGenerationError {
                    Text(nameGenerationError)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(hex: 0xffc857))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Button {
                    Task { await generateNames(replaceCurrentName: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(VeloraRedesign.text)
                        .frame(width: 28, height: 28)
                        .veloraGlass(in: Circle())
                }
                .buttonStyle(VeloraPressButtonStyle())
                .disabled(isGeneratingNames)
            }

            TextField(text: $name, prompt: Text("Her name…")
                .font(VeloraRedesign.sans(19, .semibold))
                .foregroundStyle(VeloraRedesign.textMuted)) {
                Text("Her name")
            }
                .font(VeloraRedesign.sans(19, .bold))
                .foregroundStyle(VeloraRedesign.text)
                .tint(VeloraRedesign.rose)
                .focused($isNameFieldFocused)
                .onChange(of: name) { _, newValue in
                    if newValue.count > 24 { name = String(newValue.prefix(24)) }
                }
                .padding(.horizontal, 19)
                .frame(height: 56)
                .veloraGlass(in: RoundedRectangle(cornerRadius: 22))
                .overlay(
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(isNameFieldFocused ? VeloraRedesign.rose : .clear, lineWidth: 1)
                )

            if !nameSuggestions.isEmpty {
                Text("OR PICK ONE")
                    .font(VeloraRedesign.sans(12, .heavy))
                    .tracking(12 * 0.16)
                    .foregroundStyle(VeloraRedesign.textMuted)
                    .padding(.top, 22)
                    .padding(.bottom, 11)

                HStack(spacing: 8) {
                    ForEach(nameSuggestions, id: \.self) { suggestion in
                        Button {
                            name = suggestion
                        } label: {
                            Text(suggestion)
                                .font(VeloraRedesign.sans(13.5, .bold))
                                .foregroundStyle(name == suggestion ? VeloraRedesign.ctaText : VeloraRedesign.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 15)
                                .frame(height: 38)
                                .background(name == suggestion ? VeloraRedesign.ctaGradient : VeloraRedesign.glassTint, in: Capsule())
                                .overlay(Capsule().stroke(name == suggestion ? AnyShapeStyle(VeloraRedesign.glassRim) : AnyShapeStyle(VeloraRedesign.border), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .veloraGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: VeloraRedesign.shadowViolet.opacity(0.35), radius: 16, x: 0, y: 6)
    }

    private func generationErrorRow(_ failure: AvatarGenerationFailure) -> some View {
        let message: String
        let actionTitle: LocalizedStringKey
        let action: () -> Void
        switch failure {
        case .insufficientEnergy:
            message = String(localized: "Not enough Energy. An avatar costs \(IAPProductCatalog.standardImageCost) Energy.")
            actionTitle = "Top up Energy"
            action = { storeDestination = .energy }
        case .retry(let reason):
            message = reason
            actionTitle = "Retry"
            action = { Task { await generateAvatars(regenerate: true) } }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(hex: 0xffc857))
                Text(message)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeloraRedesign.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(actionTitle, action: action)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(VeloraRedesign.text)
                .buttonStyle(.plain)
        }
        .padding(12)
        .background(VeloraRedesign.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(VeloraRedesign.border, lineWidth: 1))
    }

    /// Draft §4.1 bottom hint, five variants by step (checklist §4.2):
    /// the default "pick one, auto-advance" line, optional steps add
    /// "· 也可以 Skip", Advanced points at Next, Finish depends on
    /// whether a name is set yet.
    private var bottomHint: String {
        switch step {
        case .heritage, .bodyType, .fantasyOrigin:
            return String(localized: "Pick one to continue · Skip is OK too")
        case .advanced:
            return String(localized: "Tap Next when ready, or Skip")
        case .profile:
            return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "Name her, then tap Next")
                : String(localized: "All set — bring her to your side")
        default:
            return String(localized: "Pick one to continue")
        }
    }

    private var bottomAction: some View {
        HStack(spacing: 10) {
            wizardBackButton
            if step == .heritage || step == .bodyType || step == .fantasyOrigin || step == .advanced {
                wizardSkipButton
            }
            wizardContinueButton
        }
    }

    private var wizardBackButton: some View {
        Button(action: goBack) {
            Text("Back")
                .font(VeloraRedesign.sans(14.5, .heavy))
                .foregroundStyle(VeloraRedesign.textSecondary)
                .padding(.horizontal, 20)
                .frame(minHeight: 52)
                .legacyButtonDecoration { $0.veloraPanel(in: Capsule()) }
        }
        .nativeGlassButton(legacy: VeloraPressButtonStyle())
        .disabled(step == .archetype)
        .opacity(step == .archetype ? 0.35 : 1)
    }

    private var wizardSkipButton: some View {
        Button("Skip") { cancelAutoAdvance(); advance() }
            .font(VeloraRedesign.sans(14, .heavy))
            .foregroundStyle(VeloraRedesign.textMuted)
            .frame(minWidth: 44, minHeight: 44)
            .buttonStyle(.plain)
    }

    private var wizardContinueButton: some View {
        let isFinish = step == .profile
        let title: LocalizedStringKey = isFinish ? "Bring her to life" : "Next"
        let needsName = isFinish && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return Button {
            cancelAutoAdvance()
            if !isFinish {
                advance()
            } else if visibility == "Public" {
                publicationPrompt = PublicationPrompt(companionID: nil)
            } else {
                save(acceptance: nil)
            }
        } label: {
            Text(title)
                .font(VeloraRedesign.sans(15.5, .heavy))
                .foregroundStyle(VeloraRedesign.ctaText)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .legacyButtonDecoration { label in
                    label
                        .background(VeloraRedesign.ctaGradient, in: Capsule())
                        .overlay(Capsule().strokeBorder(VeloraRedesign.glassRim, lineWidth: 1))
                        .shadow(color: needsName ? .clear : VeloraRedesign.shadowRose.opacity(0.45), radius: needsName ? 0 : 34, x: 0, y: needsName ? 0 : 18)
                }
        }
        .nativeProminentGlassButton(tint: VeloraRedesign.rose, legacy: VeloraPressButtonStyle())
        .disabled(needsName)
        .opacity(needsName ? 0.38 : 1)
    }

    private func optionSections(_ sections: [OptionSection], selected: String, onSelect: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 12) {
                    if sections.count > 1, let title = section.title {
                        Text(LocalizedStringKey(title))
                            .font(VeloraRedesign.display(23, .semibold))
                            .foregroundStyle(VeloraRedesign.text)
                    }
                    // Owner 2026-12-10: every step picks by photo — the
                    // text-row menu ("一级菜单") is gone. All option steps
                    // render the same 3-column photo-tile grid the Visual
                    // Style step used to have alone.
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 11), count: 3), spacing: 11) {
                        ForEach(section.options) { option in
                            CreateOptionTile(option: option, isSelected: isSelected(option, selected: selected)) {
                                onSelect(option.title)
                            }
                        }
                    }
                }
            }
        }
    }

    private func vibeSection(options: [CreationOption]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 11), count: 3), spacing: 11) {
            ForEach(options) { option in
                CreateOptionTile(option: option, isSelected: selectedVibeTags.contains(option.title)) {
                    if option.title == "Custom" {
                        customStepText = ""
                        customStepTarget = .vibeTags
                    } else {
                        selectedVibeTags = [option.title]
                        scheduleAutoAdvance()
                    }
                }
            }
        }
    }

    private func isSelected(_ option: CreationOption, selected: String) -> Bool {
        option.title == selected || (option.title == "Custom" && isCustomArchetype(selected))
    }

    private func isCustomArchetype(_ value: String) -> Bool {
        step == .archetype && !standardArchetypeTitles.contains(value)
    }

    private var standardArchetypeTitles: Set<String> {
        [
            "Girl Next Door",
            "Ice Queen",
            "Femme Fatale",
            "Dominant Boss",
            "Shy Nerd",
            "Rebel",
            "Golden Retriever Boyfriend",
            "Bad Boy",
            "Elegant Stranger"
        ]
    }

    private func selectArchetype(_ value: String) {
        guard value == "Custom" else {
            archetype = value
            scheduleAutoAdvance()
            return
        }
        customArchetypeText = isCustomArchetype(archetype) ? archetype : ""
        showingCustomArchetypeInput = true
    }

    private func commitCustomArchetype() {
        let cleanValue = customArchetypeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanValue.isEmpty else { return }
        archetype = cleanValue
        customArchetypeText = ""
        scheduleAutoAdvance()
    }

    private func selectCustomOrApply(_ value: String, for targetStep: CreationStep, apply: @escaping (String) -> Void) {
        if value == "Custom" {
            customStepText = ""
            customStepError = nil
            customStepTarget = targetStep
        } else {
            apply(value)
            scheduleAutoAdvance()
        }
    }

    private func commitCustomStep() {
        let clean = customStepText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let target = customStepTarget else {
            customStepTarget = nil
            return
        }
        // Batch 3: a custom age must be unambiguously adult. Anything
        // under 18 — numeric or in words — is rejected here and never
        // reaches the prompt or the submit request.
        if target == .ageRange, !Self.isAdultCustomAge(clean) {
            customStepError = String(localized: "Companions must be adults. Enter an age of 18 or older.")
            return
        }
        customStepError = nil
        switch target {
        case .visualStyle: visualStyle = clean
        case .genderIdentity: genderIdentity = clean
        case .heritage: heritage = clean
        case .ageRange: ageRange = clean
        case .bodyType: bodyType = clean
        case .vibeTags: selectedVibeTags = [clean]
        case .relationshipDynamic: relationshipDynamic = clean
        case .spiceLevel: spiceLevel = clean
        case .role: role = clean
        case .fantasyOrigin: fantasyOrigin = clean
        default: break
        }
        customStepText = ""
        customStepTarget = nil
        scheduleAutoAdvance()
    }

    /// True only when custom age text is unambiguously adult (18-120)
    /// and carries no minor-coded wording. Free text with no stated age
    /// (e.g. "mature") is rejected — the age must be stated, not implied.
    /// Adult forms that must pass: "25", "28-35", "18.5", "twenty-five",
    /// "eighteen", "十八岁", "二十五岁", and "5'6\", 25" (height is not age).
    private static func isAdultCustomAge(_ text: String) -> Bool {
        var normalized = text.lowercased()
        normalized = normalized.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? normalized
        normalized = normalized.replacingOccurrences(of: "歲", with: "岁")

        // ASCII minor words match whole tokens only, so "eighteen" and
        // "nineteen" are not blocked by containing "teen".
        let minorTokens: Set<String> = [
            "teen", "teenager", "teenagers", "underage", "minor", "child",
            "children", "kid", "kids", "schoolgirl", "schoolboy",
            "loli", "shota"
        ]
        let tokens = normalized.split { !$0.isLetter }.map(String.init)
        if tokens.contains(where: { minorTokens.contains($0) }) { return false }
        let minorPhrases = [
            "school girl", "school boy", "high school", "middle school",
            "elementary school", "school uniform", "school student",
            "未成年", "少年", "少女", "儿童", "小孩", "十几岁", "学生妹",
            "高中", "初中", "中学生", "高中生", "校服", "未满十八", "未满18"
        ]
        if minorPhrases.contains(where: { normalized.contains($0) }) { return false }

        // Height/weight figures are not ages: drop 5'6" / 5 ft / 165 cm /
        // 60 kg style fragments before looking for age numbers.
        var scrubbed = normalized
        for pattern in [#"\d+\s*'\s*\d+\s*"?"#, #"\d+(?:\.\d+)?\s*(?:ft|feet|cm|kg|lbs?)\b"#] {
            scrubbed = scrubbed.replacingOccurrences(
                of: pattern, with: " ", options: .regularExpression)
        }

        func isAdult(_ ages: [Double]) -> Bool {
            !ages.isEmpty && ages.allSatisfy { $0 >= 18 && $0 <= 120 }
        }

        // 1. Digit ages ("25", "28-35", "18.5"; "15-18" is blocked).
        let digitAges = scrubbed
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .compactMap { Double($0) }
        if !digitAges.isEmpty { return isAdult(digitAges) }

        // 2. Chinese numeral ages ("十八岁", "二十五"; "十七岁" is blocked).
        if let chinese = chineseAgeValue(in: scrubbed) {
            return isAdult([Double(chinese)])
        }

        // 3. English number words ("twenty-five", "eighteen", "seventeen").
        return isAdult(englishNumberWordAges(in: scrubbed))
    }

    /// Parses 一-九十九 style numerals, preferring one followed by 岁.
    private static func chineseAgeValue(in text: String) -> Int? {
        let digits: [Character: Int] = [
            "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9
        ]
        func value(of chars: [Character]) -> Int? {
            guard !chars.isEmpty else { return nil }
            if let tenIndex = chars.firstIndex(of: "十") {
                let tens = tenIndex == 0 ? 1 : digits[chars[tenIndex - 1]]
                let ones = tenIndex == chars.count - 1 ? 0 : digits[chars[tenIndex + 1]]
                guard let tens, let ones, chars.count <= 3 else { return nil }
                return tens * 10 + ones
            }
            guard chars.count == 1, let single = digits[chars[0]] else { return nil }
            return single
        }
        let numeralChars = Set("一二两三四五六七八九十")
        var run: [Character] = []
        var fallback: Int?
        for char in text + " " {
            if numeralChars.contains(char) {
                run.append(char)
            } else {
                if let parsed = value(of: run) {
                    if char == "岁" { return parsed }
                    if fallback == nil { fallback = parsed }
                }
                run = []
            }
        }
        return fallback
    }

    /// Parses English number words, including compounds ("twenty-five").
    private static func englishNumberWordAges(in text: String) -> [Double] {
        let ones: [String: Int] = [
            "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
            "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
            "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
            "fifteen": 15, "sixteen": 16, "seventeen": 17,
            "eighteen": 18, "nineteen": 19
        ]
        let tens: [String: Int] = [
            "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
            "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
        ]
        let words = text.split { !$0.isLetter }.map(String.init)
        var ages: [Double] = []
        var index = 0
        while index < words.count {
            if let ten = tens[words[index]] {
                if index + 1 < words.count, let one = ones[words[index + 1]], one < 10 {
                    ages.append(Double(ten + one))
                    index += 2
                } else {
                    ages.append(Double(ten))
                    index += 1
                }
            } else if let value = ones[words[index]] {
                ages.append(Double(value))
                index += 1
            } else {
                index += 1
            }
        }
        return ages
    }

    /// Bottom-sheet replacement for the two native custom-input alerts
    /// (Custom Archetype + per-step Custom). A native `.alert` only offers
    /// a single-line TextField in a small window, so long custom text was
    /// unreadable; this sheet uses a scrolling multi-line TextEditor.
    /// Done/Cancel keep the
    /// old behaviour: Done runs the same commit, Cancel clears the text.
    private struct CustomInputSheet: View {
        let title: String
        let subtitle: String
        let placeholder: String
        @Binding var text: String
        var errorText: String? = nil
        let onDone: () -> Void
        let onCancel: () -> Void

        @FocusState private var editorFocused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(VeloraRedesign.display(28, .semibold))
                    .foregroundStyle(VeloraRedesign.text)
                Text(errorText ?? subtitle)
                    .font(VeloraRedesign.sans(15, .medium))
                    .foregroundStyle(errorText == nil ? VeloraRedesign.textSecondary : VeloraRedesign.rose)
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(VeloraRedesign.textMuted)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)
                    }
                    TextEditor(text: $text)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(VeloraRedesign.text)
                        .tint(VeloraRedesign.rose)
                        .scrollContentBackground(.hidden)
                        .focused($editorFocused)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                }
                .frame(minHeight: 160)
                .veloraInput(in: RoundedRectangle(cornerRadius: 22))
                HStack {
                    Spacer()
                    Text("\(text.count)")
                        .font(VeloraRedesign.sans(12, .medium))
                        .foregroundStyle(VeloraRedesign.textMuted)
                }
                HStack(spacing: 12) {
                    Button { onCancel() } label: {
                        Text(String(localized: "Cancel"))
                            .font(VeloraRedesign.sans(15.5, .heavy))
                            .foregroundStyle(VeloraRedesign.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .legacyButtonDecoration { $0.veloraPanel(in: Capsule()) }
                    }
                    .nativeGlassButton(legacy: VeloraPressButtonStyle())
                    Button { onDone() } label: {
                        Text(String(localized: "Done"))
                            .font(VeloraRedesign.sans(15.5, .heavy))
                            .foregroundStyle(VeloraRedesign.ctaText)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .legacyButtonDecoration { label in
                                label
                                    .background(VeloraRedesign.ctaGradient, in: Capsule())
                                    .overlay(Capsule().strokeBorder(VeloraRedesign.glassRim, lineWidth: 1))
                                    .shadow(color: VeloraRedesign.shadowRose.opacity(0.42), radius: 30, x: 0, y: 16)
                            }
                    }
                    .nativeProminentGlassButton(tint: VeloraRedesign.rose, legacy: VeloraPressButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .presentationDetents([.medium, .large])
            .nativeSheetBackground(legacy: VeloraRedesign.background2)
            .onAppear { editorFocused = true }
        }
    }

    private var customStepAlertTitle: String {
        guard let target = customStepTarget else { return "" }
        return String(localized: "Custom \(target.title)")
    }

    @MainActor
    private func generateProfilePreview() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await generateNames(replaceCurrentName: true) }
            group.addTask { await generateAvatars(regenerate: false) }
        }
    }

    @MainActor
    private func generateNames(replaceCurrentName: Bool) async {
        let account = AccountLocalCache.accountID
        isGeneratingNames = true
        nameGenerationError = nil
        // Pre-send account check (see generateCompanionImage).
        guard AccountLocalCache.isStillCurrent(account) else { isGeneratingNames = false; return }
        do {
            let suggestions = try await dependencies.nameSuggestionService.suggestNames(for: creationParameters)
            guard AccountLocalCache.isStillCurrent(account) else { isGeneratingNames = false; return }
            nameSuggestions = suggestions
            if replaceCurrentName, let first = suggestions.first {
                name = first
            }
            if suggestions.isEmpty {
                nameGenerationError = "No names returned. Type a custom name."
            }
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                nameGenerationError = "Name generation failed. Type a custom name or retry."
            }
        }
        isGeneratingNames = false
    }

    @MainActor
    private func generateAvatars(regenerate: Bool) async {
        let account = AccountLocalCache.accountID
        // Signed out, creation is local: uploaded/system avatars work,
        // generated avatars (Energy) prompt sign-in instead of failing
        // against a guest wallet that does not exist.
        guard account != nil else {
            avatarGenerationError = .retry(String(localized: "Sign in with Apple to generate avatars. You can still create with your own photo."))
            return
        }
        if regenerate {
            avatarRegenerateCount += 1
        }
        isGeneratingAvatars = true
        avatarGenerationError = nil
        // Owner's three rules: no image → free, system image → free,
        // uploaded photo → generation locks to that face until its X is tapped.
        let reference = selectedAvatarImage.flatMap { veloraResizedJPEGB64($0, maxDimension: 768) }
        // Face-lock generation requires the authorization affirmation.
        if reference != nil, !faceLockAuthorized {
            isGeneratingAvatars = false
            avatarStatus = String(localized: "Please confirm the photo authorization first.")
            return
        }
        // Pre-send account check (see generateCompanionImage): the uploaded
        // reference photo belongs to the starting account.
        guard AccountLocalCache.isStillCurrent(account) else { isGeneratingAvatars = false; return }
        do {
            let candidates = try await dependencies.avatarGenerationService.generateAvatars(
                for: creationParameters,
                regenerateCount: avatarRegenerateCount,
                referenceImageB64: reference,
                faceLockAuthorized: reference != nil && faceLockAuthorized
            )
            guard AccountLocalCache.isStillCurrent(account) else { isGeneratingAvatars = false; return }
            avatarCandidates = candidates
            if let first = candidates.first {
                // Keep selectedAvatarImage: it's the live face-lock reference,
                // shown again if the user X-es the generated result away.
                avatarSource = .generatedImage(urlString: first.urlString, prompt: first.prompt)
                avatarReferenceAssetID = first.referenceAssetID
                avatarStatus = regenerate
                    ? String(localized: "Regenerated avatar selected.")
                    : String(localized: "Generated avatar selected.")
                isRevealingAvatars = true
                Task {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    withAnimation(.easeOut(duration: 0.85)) {
                        isRevealingAvatars = false
                    }
                }
            } else {
                avatarGenerationError = .retry(String(localized: "No avatar candidates returned. Please retry."))
            }
        } catch ImageError.insufficientEnergy {
            if AccountLocalCache.isStillCurrent(account) {
                avatarGenerationError = .insufficientEnergy
            }
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                avatarGenerationError = .retry(String(localized: "Avatar generation failed. Please retry."))
            }
        }
        isGeneratingAvatars = false
    }

    private func goBack() {
        cancelAutoAdvance()
        guard step != .archetype else {
            onBack()
            return
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            step = step.previous
        }
    }

    private func advance() {
        let nextStep = step.next
        withAnimation(.spring(response: 0.28, dampingFraction: 0.9)) {
            if nextStep == .profile && greeting.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                greeting = defaultGreeting
            }
            step = nextStep
        }
        if nextStep == .profile && avatarCandidates.isEmpty && nameSuggestions.isEmpty {
            Task { await generateProfilePreview() }
        }
    }

    /// Draft §4.2: picking an option advances after 300ms, so the
    /// selection state is visible before the step changes. Any explicit
    /// navigation (Back / Skip / Next) cancels the pending advance.
    private func scheduleAutoAdvance() {
        cancelAutoAdvance()
        autoAdvanceTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await MainActor.run { advance() }
        }
    }

    private func cancelAutoAdvance() {
        autoAdvanceTask?.cancel()
        autoAdvanceTask = nil
    }

    private func save(acceptance: PublicationAcceptance?) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        let draft = CompanionProfileDraft(
            displayName: cleanName,
            age: ageValue,
            relationshipStyle: relationshipDynamic,
            personalityTags: Array(([archetype] + selectedVibeTags.sorted()).prefix(6)),
            visualDirection: visualPrompt,
            voicePreference: voiceId,
            avatarSource: avatarSource,
            avatarReferenceAssetID: avatarCandidates.first != nil ? avatarReferenceAssetID : nil,
            backstory: backstory.trimmingCharacters(in: .whitespacesAndNewlines),
            greeting: greetingText,
            exampleLine: exampleLine.trimmingCharacters(in: .whitespacesAndNewlines),
            visibility: visibility
        )
        onSave(draft, acceptance)
    }

    @MainActor
    private func loadAvatar(from item: PhotosPickerItem?) async {
        guard let item else { return }
        let account = AccountLocalCache.accountID
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                if AccountLocalCache.isStillCurrent(account) { avatarStatus = "Could not read this image." }
                return
            }
            guard AccountLocalCache.isStillCurrent(account) else { return }
            let jpegData = image.jpegData(compressionQuality: 0.88) ?? data
            let id = UUID().uuidString
            let saved = try CompanionAvatarStore().saveAvatarData(jpegData, id: id)
            // Same orphan as the edit screen: re-picking before saving left the
            // earlier UUID file on disk with nothing pointing at it.
            if let previous = uploadedAvatarSource {
                CompanionAvatarStore().deleteAvatar(previous)
            }
            avatarSource = saved
            avatarReferenceAssetID = nil
            selectedAvatarImage = image
            uploadedAvatarSource = saved
            // The photo replaces whatever the system generated — and from now
            // on Regenerate keeps this face (owner rule: uploaded image ⇒
            // face-locked generation).
            avatarCandidates = []
            avatarStatus = String(localized: "Photo saved — Regenerate will keep this face.")
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                avatarStatus = "Photo import failed: \(error.localizedDescription)"
            }
        }
    }

    /// X on the avatar box peels the top layer: a generated image first
    /// (falling back to the uploaded photo if one is set), then the uploaded
    /// photo itself, leaving a blank box that generates freely.
    private func clearTopAvatarLayer() {
        if avatarCandidates.first != nil {
            avatarCandidates = []
            avatarReferenceAssetID = nil
            if let uploadedAvatarSource {
                avatarSource = uploadedAvatarSource
                avatarStatus = String(localized: "Back to your photo — Regenerate keeps this face.")
            } else {
                avatarSource = .bundledAsset(name: "avatar_placeholder")
                avatarStatus = nil
            }
        } else if selectedAvatarImage != nil {
            selectedAvatarImage = nil
            if let uploadedAvatarSource {
                CompanionAvatarStore().deleteAvatar(uploadedAvatarSource)
            }
            uploadedAvatarSource = nil
            selectedPhotoItem = nil
            avatarSource = .bundledAsset(name: "avatar_placeholder")
            avatarStatus = nil
        }
    }

    private var ageValue: Int {
        switch ageRange {
        case "18-21": return 21
        case "22-27": return 24
        case "28-35": return 30
        case "36-45": return 38
        case "45+": return 46
        default:
            // Custom age text: use its leading number, clamped to the minimum
            // supported age.
            // ("25", "25-30", "30岁" all resolve sensibly).
            let leadingDigits = ageRange.prefix { $0.isNumber }
            return max(Int(leadingDigits) ?? 30, 18)
        }
    }

    private var voiceId: String {
        VeloraTTSService.voicePresets.first { $0.name == voiceLabel }?.id
            ?? VeloraTTSService.voicePresets[0].id
    }

    private var visualPrompt: String {
        [
            "Archetype: \(archetype)",
            "Visual style: \(visualStyle)",
            "Gender and identity: \(genderIdentity)",
            "Heritage: \(heritage)",
            "Age range: \(ageRange)",
            "Body type: \(bodyType)",
            "Spice level: \(spiceLevel)",
            "Voice direction: \(voiceLabel)",
            "Role: \(role)",
            "Fantasy origin: \(fantasyOrigin)",
            "Visibility intent: \(visibility)"
        ].joined(separator: ". ")
    }

    private var creationParameters: CompanionCreationParameters {
        CompanionCreationParameters(
            archetype: archetype,
            visualStyle: visualStyle,
            identity: genderIdentity,
            heritage: heritage,
            ageRange: ageRange,
            age: ageValue,
            bodyType: bodyType,
            vibe: selectedVibeTags.sorted().first ?? "Confident & Bossy",
            dynamic: relationshipDynamic,
            spiceLevel: spiceLevel,
            voice: voiceLabel,
            role: role,
            fantasyOrigin: fantasyOrigin,
            visibility: visibility
        )
    }

    private var greetingText: String {
        let cleanGreeting = greeting.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanGreeting.isEmpty ? defaultGreeting : cleanGreeting
    }

    // Match values ("Femme Fatale", "Secret Romance", …) are the stored
    // English option strings and must stay untranslated; only the returned
    // display text goes through String(localized:) — it ends up in a
    // Text(String) placeholder, which never hits the catalog on its own.
    private var defaultGreeting: String {
        switch (archetype, relationshipDynamic) {
        case ("Femme Fatale", "Secret Romance"):
            return String(localized: "You came… I was starting to think you would not show.")
        case ("Ice Queen", "Slow Burn"):
            return String(localized: "You are late. I was starting to think you preferred the silence.")
        case ("Girl Next Door", "Friends to Lovers"):
            return String(localized: "Hey, you made it. I saved you the good spot.")
        case ("Dominant Boss", "Rival Crush"):
            return String(localized: "Close the door. I want your full attention.")
        default:
            switch relationshipDynamic {
            case "Girlfriend Experience":
                return String(localized: "There you are. I was hoping you would come back to me.")
            case "Secret Romance":
                return String(localized: "You came. I should pretend I was not waiting.")
            case "Slow Burn":
                return String(localized: "Take your time. I like when the tension has room to breathe.")
            case "Friends to Lovers":
                return String(localized: "I missed this. Just us, no pressure.")
            case "Possessive Partner":
                return String(localized: "I was wondering when you would remember who misses you most.")
            case "Comfort & Cuddles":
                return String(localized: "Come here. You look like you need somewhere soft to land.")
            case "Messy Chemistry":
                return String(localized: "This is a bad idea. So why does it feel this good?")
            case "Soulmate":
                return String(localized: "I knew I would feel you before I saw you.")
            case "Rival Crush":
                return String(localized: "Try not to look so pleased to see me.")
            default:
                let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                return displayName.isEmpty
                    ? String(localized: "Hi, I was waiting for you.")
                    : String(localized: "Hi, I am \(displayName). I was waiting for you.")
            }
        }
    }
}

private func userFacingErrorMessage(_ error: Error) -> String {
    if let urlError = error as? URLError {
        let debugPrefix = "URLError \(urlError.errorCode) \(urlError.code)"
        print("Velora chat request failed: \(debugPrefix) - \(urlError.localizedDescription)")
        switch urlError.code {
        case .cannotConnectToHost, .notConnectedToInternet, .networkConnectionLost, .timedOut:
            return "Cannot connect to Velora Gateway. \(debugPrefix). \(urlError.localizedDescription)"
        default:
            return "Network request failed. \(debugPrefix). \(urlError.localizedDescription)"
        }
    }
    print("Velora chat request failed: \(error)")
    return error.localizedDescription
}

private enum CreationStep: Int, CaseIterable {
    case archetype
    case visualStyle
    case genderIdentity
    case heritage
    case ageRange
    case bodyType
    case vibeTags
    case relationshipDynamic
    case spiceLevel
    case voice
    case role
    case fantasyOrigin
    case visibility
    case advanced
    case profile

    // String(localized:) here, because the consumer is `Text(step.title)`
    // with a String variable — that renders verbatim and never hits the
    // catalog (this is how Spice/Role shipped untranslated, owner report
    // 2026-07-18).
    var title: String {
        switch self {
        case .archetype: return String(localized: "Archetype")
        case .visualStyle: return String(localized: "Visual Style")
        case .genderIdentity: return String(localized: "Identity")
        case .heritage: return String(localized: "Heritage")
        case .ageRange: return String(localized: "Age")
        case .bodyType: return String(localized: "Body")
        case .vibeTags: return String(localized: "Vibe")
        case .relationshipDynamic: return String(localized: "Dynamic")
        case .spiceLevel: return String(localized: "Spice")
        case .voice: return String(localized: "Voice")
        case .role: return String(localized: "Role")
        case .fantasyOrigin: return String(localized: "Origin")
        case .visibility: return String(localized: "Visibility")
        case .advanced: return String(localized: "Advanced")
        case .profile: return String(localized: "Finish")
        }
    }

    /// Draft step sub-copy (checklist §4.1/§4.2), only where it matches
    /// this app's step. Identity is gender here, not the draft's name
    /// step, so it gets a neutral line; Advanced and Finish carry their
    /// own subtitles in their sections.
    var subtitle: String? {
        switch self {
        case .archetype: return String(localized: "Pick her archetype — this sets how she carries herself.")
        case .visualStyle: return String(localized: "Her visual style for photos and moments.")
        case .genderIdentity: return String(localized: "How she presents herself.")
        case .heritage: return String(localized: "Where her features and roots come from.")
        case .ageRange: return String(localized: "She is an adult — pick her age range.")
        case .bodyType: return String(localized: "How she looks in photos.")
        case .vibeTags: return String(localized: "The feeling she gives you, day to day.")
        case .relationshipDynamic: return String(localized: "What the two of you are to each other.")
        case .spiceLevel: return String(localized: "You can adjust this any time in her settings.")
        case .voice: return String(localized: "Tap one — she will say hello in that voice.")
        case .role: return String(localized: "Who she is in her own life, when she is not with you.")
        case .fantasyOrigin: return String(localized: "Where your story starts.")
        case .visibility: return String(localized: "Private by default. Public companions go through review before they appear for everyone.")
        case .advanced: return nil
        case .profile: return String(localized: "Check everything. Tap any row to change that step.")
        }
    }

    var next: CreationStep {
        CreationStep(rawValue: min(rawValue + 1, CreationStep.profile.rawValue)) ?? .profile
    }

    var previous: CreationStep {
        CreationStep(rawValue: max(rawValue - 1, CreationStep.archetype.rawValue)) ?? .archetype
    }
}

private struct CreationOption: Identifiable, Equatable {
    let id: String
    let title: String
    let emoji: String
    let subtitle: String?

    init(_ title: String, _ emoji: String, _ subtitle: String? = nil) {
        self.id = title
        self.title = title
        self.emoji = emoji
        self.subtitle = subtitle
    }
}

private struct OptionSection: Identifiable {
    let id = UUID()
    let title: String?
    let options: [CreationOption]

    init(title: String? = nil, options: [CreationOption]) {
        self.title = title
        self.options = options
    }
}

/// Voice play button gradient (checklist §4.5 `.play-mini`: 36px circle,
/// #FFB9D2 → #E56B9C, white 13px icon). Also used for the voice medallion
/// that replaces the preset emoji.
private let voicePlayGradient = LinearGradient(
    colors: [Color(hex: 0xFFB9D2), Color(hex: 0xE56B9C)],
    startPoint: .top, endPoint: .bottom
)

private struct VoicePresetRow: View {
    let preset: VeloraTTSService.VoicePreset
    let isSelected: Bool
    let isPlaying: Bool
    let onSelect: () -> Void
    let onTogglePlay: () -> Void

    var body: some View {
        HStack(spacing: 13) {
            Button(action: onTogglePlay) {
                Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(voicePlayGradient, in: Circle())
                    .shadow(color: VeloraRedesign.shadowRose.opacity(0.5), radius: 16, x: 0, y: 8)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "Stop voice sample" : "Play voice sample")
            Button(action: onSelect) {
                HStack(spacing: 13) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name)
                            .font(VeloraRedesign.sans(15.5, .heavy))
                            .foregroundStyle(VeloraRedesign.text)
                        Text(LocalizedStringKey(preset.description))
                            .font(VeloraRedesign.sans(12.5))
                            .foregroundStyle(VeloraRedesign.textSecondary)
                    }
                    Spacer(minLength: 0)
                    CreateSelectionIndicator(isSelected: isSelected)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 10)
        .background(
            isSelected ? VeloraRedesign.optionSelectedTint : LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.45)], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .shadow(color: .black.opacity(0.28), radius: 24, x: 0, y: 12)
        .shadow(color: isSelected ? VeloraRedesign.shadowRose.opacity(0.45) : .clear, radius: 14, x: 0, y: 4)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    VeloraRedesign.border,
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        }
    }
}

/// Photo art + fallback symbol for Create option tiles (Midnight Rose
/// reskin 2026-12-10, checklist §4.3/§4.4). Option titles are the stable
/// English match values, so the tile looks its visual up by title — the
/// CreationOption model and every call site are untouched, and no emoji is
/// rendered anywhere in the wizard anymore.
/// Photos are bundled character art (Assets.xcassets `velora_*`), picked
/// from the actual pictures: Seraphine is the Femme Fatale flagship,
/// Chloe the girl next door, Elise the Ice Queen, Nina the shy piano
/// student; Valentina's night-office power suit is the Dominant Boss (and
/// the draft's Photoreal tile), Vivienne's candlelit wine bar is the
/// Elegant Stranger (and the Bartender), Ruby's red hair + casual tee is
/// the Rebel, Felix's sunny porch smile is the Golden Retriever
/// Boyfriend, Kael's tattoos + biker leather is the Bad Boy (and the
/// Tattoo Artist), Sua on stage is the Rockstar, Dante's red eyes +
/// gothic library is the Vampire, Morgana's black lace + moon choker is
/// the Witch / Fantasy, Yuki's anime school uniform is the Anime tile
/// (the draft maps Anime to ivy-live.webp, which is not in the app
/// bundle), Aria's moody studio portrait is the Writer. Comic, Trans
/// Masc, South Asian, every Age, every Build, Clingy / Bratty / Sarcastic
/// and Innocent / Spicy use purpose-generated `redesign_create_*` portraits
/// (2026-12-11, all 3:4 900x1200). Options with no fitting person —
/// gender, heritage, dynamic, and the generic Custom — get a refined
/// gradient + SF Symbol placeholder instead of a photo (a specific
/// character's face must not stand in for a gender or a heritage).
private struct CreationOptionArt {
    let imageName: String?
    let symbol: String
}

private func creationOptionArt(for title: String) -> CreationOptionArt {
    switch title {
    // Archetype — a seed character embodies each one.
    case "Girl Next Door": return CreationOptionArt(imageName: "velora_chloe", symbol: "person.fill")
    case "Ice Queen": return CreationOptionArt(imageName: "velora_elise", symbol: "snowflake")
    case "Femme Fatale": return CreationOptionArt(imageName: "velora_seraphine", symbol: "moon.stars.fill")
    case "Dominant Boss": return CreationOptionArt(imageName: "velora_valentina", symbol: "briefcase.fill")
    case "Shy Nerd": return CreationOptionArt(imageName: "velora_nina", symbol: "book.fill")
    case "Rebel": return CreationOptionArt(imageName: "velora_ruby", symbol: "bolt.fill")
    case "Golden Retriever Boyfriend": return CreationOptionArt(imageName: "velora_felix", symbol: "sun.max.fill")
    case "Bad Boy": return CreationOptionArt(imageName: "velora_kael", symbol: "flame.fill")
    case "Elegant Stranger": return CreationOptionArt(imageName: "velora_vivienne", symbol: "wineglass.fill")
    case "Photoreal": return CreationOptionArt(imageName: "redesign_velora_valentina", symbol: "camera.fill")
    case "Anime": return CreationOptionArt(imageName: "redesign_velora_ivy", symbol: "sparkles")
    case "3D Cinematic": return CreationOptionArt(imageName: "redesign_velora_elise", symbol: "film.fill")
    case "Fantasy": return CreationOptionArt(imageName: "velora_morgana", symbol: "moon.stars.fill")
    // Vibe — characters whose picture carries the feeling.
    case "Confident & Bossy": return CreationOptionArt(imageName: "velora_valentina", symbol: "crown.fill")
    case "Shy & Sweet": return CreationOptionArt(imageName: "velora_nina", symbol: "heart.fill")
    case "Bratty": return CreationOptionArt(imageName: "redesign_create_vibe_tsundere", symbol: "star.fill")
    case "Cold but Caring": return CreationOptionArt(imageName: "velora_elise", symbol: "snowflake")
    case "Dominant": return CreationOptionArt(imageName: "velora_seraphine", symbol: "crown.fill")
    case "Nurturing": return CreationOptionArt(imageName: "velora_chloe", symbol: "heart.fill")
    // Role — characters whose picture is the job.
    case "Writer": return CreationOptionArt(imageName: "velora_aria", symbol: "square.and.pencil")
    case "CEO": return CreationOptionArt(imageName: "velora_valentina", symbol: "briefcase.fill")
    case "Rockstar": return CreationOptionArt(imageName: "velora_sua", symbol: "music.note")
    case "Tattoo Artist": return CreationOptionArt(imageName: "velora_hadria", symbol: "paintbrush.fill")
    case "Bartender": return CreationOptionArt(imageName: "redesign_create_role_bartender", symbol: "wineglass.fill")
    // Origin — fantasy origins with a matching portrait.
    case "Vampire": return CreationOptionArt(imageName: "velora_dante", symbol: "moon.fill")
    case "Witch": return CreationOptionArt(imageName: "velora_morgana", symbol: "moon.stars.fill")
    // Gender — a face that presents that way.
    case "Female": return CreationOptionArt(imageName: "velora_chloe", symbol: "person.fill")
    case "Male": return CreationOptionArt(imageName: "velora_rowan", symbol: "person.fill")
    case "Trans Femme": return CreationOptionArt(imageName: "velora_aria", symbol: "person.fill")
    case "Trans Masc": return CreationOptionArt(imageName: "redesign_create_trans_masc", symbol: "person.fill")
    case "Non-binary": return CreationOptionArt(imageName: "velora_lyra", symbol: "person.2.fill")
    // Heritage — best-fit bundled portrait for each (owner 2026-12-10:
    // every option gets its photo; correct the table if a face reads wrong).
    case "White": return CreationOptionArt(imageName: "velora_elise", symbol: "globe")
    case "East Asian": return CreationOptionArt(imageName: "velora_sua", symbol: "globe")
    case "Black": return CreationOptionArt(imageName: "velora_jovana", symbol: "globe")
    case "Latina": return CreationOptionArt(imageName: "velora_carmen", symbol: "globe")
    case "South Asian": return CreationOptionArt(imageName: "redesign_create_south_asian", symbol: "globe")
    case "Middle Eastern": return CreationOptionArt(imageName: "velora_laurel", symbol: "moon.stars.fill")
    // Age — generated portraits matched to each age range (2026-12-11).
    case "18-21": return CreationOptionArt(imageName: "redesign_create_age_18_21", symbol: "hourglass")
    case "22-27": return CreationOptionArt(imageName: "redesign_create_age_22_27", symbol: "hourglass")
    case "28-35": return CreationOptionArt(imageName: "redesign_create_age_28_35", symbol: "hourglass")
    case "36-45": return CreationOptionArt(imageName: "redesign_create_age_36_45", symbol: "hourglass")
    case "45+": return CreationOptionArt(imageName: "redesign_create_age_45_plus", symbol: "hourglass")
    // Build — generated three-quarter shots matched to each build
    // (2026-12-11; the tile top-crop keeps face and waist).
    case "Petite": return CreationOptionArt(imageName: "redesign_create_body_petite", symbol: "figure.walk")
    case "Slim": return CreationOptionArt(imageName: "redesign_create_body_slim", symbol: "figure.walk")
    case "Athletic": return CreationOptionArt(imageName: "redesign_create_body_athletic", symbol: "figure.walk")
    case "Curvy": return CreationOptionArt(imageName: "redesign_create_body_curvy", symbol: "figure.walk")
    case "Pear": return CreationOptionArt(imageName: "redesign_create_body_pear", symbol: "figure.walk")
    case "Hourglass": return CreationOptionArt(imageName: "redesign_create_body_hourglass", symbol: "figure.walk")
    case "Full-figured": return CreationOptionArt(imageName: "redesign_create_body_full_figured", symbol: "figure.walk")
    case "Tall & Lean": return CreationOptionArt(imageName: "redesign_create_body_tall_lean", symbol: "figure.walk")
    // Vibe / Dynamic — the character whose picture carries the feeling.
    case "Clingy": return CreationOptionArt(imageName: "redesign_create_vibe_clingy", symbol: "heart.fill")
    case "Touch-Starved": return CreationOptionArt(imageName: "velora_nina", symbol: "heart.fill")
    case "Switch": return CreationOptionArt(imageName: "velora_morgana", symbol: "arrow.left.arrow.right")
    case "Sarcastic": return CreationOptionArt(imageName: "redesign_create_vibe_sarcastic", symbol: "quote.bubble.fill")
    case "Chaotic Wild Card": return CreationOptionArt(imageName: "velora_kael", symbol: "bolt.fill")
    case "Secret Romance": return CreationOptionArt(imageName: "velora_seraphine", symbol: "moon.stars.fill")
    case "Girlfriend Experience": return CreationOptionArt(imageName: "velora_chloe", symbol: "heart.fill")
    case "Slow Burn": return CreationOptionArt(imageName: "velora_aria", symbol: "flame.fill")
    case "Friends to Lovers": return CreationOptionArt(imageName: "velora_haru", symbol: "person.2.fill")
    case "Possessive Partner": return CreationOptionArt(imageName: "velora_valentina", symbol: "lock.fill")
    case "Comfort & Cuddles": return CreationOptionArt(imageName: "velora_mei", symbol: "moon.fill")
    case "Messy Chemistry": return CreationOptionArt(imageName: "velora_hadria", symbol: "bolt.fill")
    case "Soulmate": return CreationOptionArt(imageName: "velora_lyra", symbol: "infinity")
    case "Rival Crush": return CreationOptionArt(imageName: "velora_dante", symbol: "star.fill")
    // Spice — generated portraits, innocent to spicy (2026-12-11).
    case "Innocent": return CreationOptionArt(imageName: "redesign_create_spice_innocent", symbol: "leaf.fill")
    case "Sweet": return CreationOptionArt(imageName: "velora_chloe", symbol: "heart.fill")
    case "Flirty": return CreationOptionArt(imageName: "velora_ruby", symbol: "star.fill")
    case "Spicy": return CreationOptionArt(imageName: "redesign_create_spice_spicy", symbol: "flame.fill")
    // Role — the job, pictured.
    case "Yoga Instructor": return CreationOptionArt(imageName: "redesign_create_role_yoga_instructor", symbol: "leaf.fill")
    case "Personal Trainer": return CreationOptionArt(imageName: "redesign_create_role_personal_trainer", symbol: "dumbbell.fill")
    case "Detective": return CreationOptionArt(imageName: "redesign_create_role_detective", symbol: "magnifyingglass")
    // Origin — fantasy origins with a matching portrait.
    case "Human": return CreationOptionArt(imageName: "velora_renata", symbol: "person.fill")
    case "Elf": return CreationOptionArt(imageName: "velora_lyra", symbol: "leaf.fill")
    case "Space Royalty": return CreationOptionArt(imageName: "redesign_create_origin_space_royalty", symbol: "moon.stars.fill")
    // Visibility — public face vs private face.
    case "Public": return CreationOptionArt(imageName: "redesign_create_visibility_public", symbol: "globe")
    case "Private": return CreationOptionArt(imageName: "redesign_create_visibility_private", symbol: "lock.fill")
    // Comic / Android Body / Digital AI — purpose-generated art
    // (owner-generated 2026-12-11 for Android Body / Digital AI).
    case "Comic": return CreationOptionArt(imageName: "redesign_create_comic", symbol: "bolt.fill")
    case "Android Body": return CreationOptionArt(imageName: "redesign_create_origin_android", symbol: "cpu")
    case "Digital AI": return CreationOptionArt(imageName: "redesign_create_origin_digital_ai", symbol: "network")
    default: return CreationOptionArt(imageName: nil, symbol: "sparkles")
    }
}

/// Refined gradient placeholders for options with no photo (checklist
/// §4.4 — "no suitable picture" steps). Rotated by a stable
/// unicode-scalar sum, never by `hashValue` (which is randomised per
/// launch), so a tile keeps its colour between runs.
private let creationFallbackGradients: [LinearGradient] = [
    LinearGradient(colors: [Color(hex: 0xF6A8C6), Color(hex: 0xDD6D9E), Color(hex: 0x9A4A72)], startPoint: .topLeading, endPoint: .bottomTrailing),
    LinearGradient(colors: [Color(hex: 0xC792E8), Color(hex: 0x7B2FBE), Color(hex: 0x3A1A5E)], startPoint: .topLeading, endPoint: .bottomTrailing),
    LinearGradient(colors: [Color(hex: 0xFFE9BB), Color(hex: 0xDDA653), Color(hex: 0x8A5A1A)], startPoint: .topLeading, endPoint: .bottomTrailing)
]

private func creationFallbackGradientIndex(for title: String) -> Int {
    title.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 3 }
}

/// 22pt rose-gold check badge for a selected photo tile (checklist §4.4:
/// 22px circle, 12px/900 check, rose-gold gradient, rose glow).
private struct VeloraCheckBadge: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 12, weight: .black))
            .foregroundStyle(VeloraRedesign.ctaText)
            .frame(width: 22, height: 22)
            .background(VeloraRedesign.ctaGradient, in: Circle())
            .shadow(color: VeloraRedesign.shadowRose.opacity(0.55), radius: 14, x: 0, y: 6)
    }
}

private struct CreateSelectionIndicator: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            if isSelected {
                Circle().fill(VeloraRedesign.ctaGradient)
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .black))
                    .foregroundStyle(VeloraRedesign.ctaText)
            } else {
                Circle().strokeBorder(VeloraRedesign.textMuted, lineWidth: 2)
            }
        }
        .frame(width: 24, height: 24)
        .shadow(color: isSelected ? VeloraRedesign.shadowRose.opacity(0.5) : .clear, radius: 14, x: 0, y: 6)
        .accessibilityHidden(true)
    }
}

private struct CreateOptionTile: View {
    let option: CreationOption
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GeometryReader { geometry in
                optionArt(size: geometry.size)
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.45),
                                .init(color: Color(hex: 0x0A040E).opacity(0.85), location: 1)
                            ],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                    .overlay(alignment: .bottomLeading) {
                        Text(LocalizedStringKey(option.title))
                            .font(VeloraRedesign.sans(12.5, .heavy))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 11)
                            .padding(.bottom, 10)
                    }
            }
            .aspectRatio(3.0 / 3.9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(VeloraRedesign.rose, lineWidth: 2.5)
                        .padding(-2)
                } else {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(VeloraRedesign.border, lineWidth: 1)
                }
            }
            .shadow(color: .black.opacity(0.38), radius: 12, x: 0, y: 8)
        }
        .buttonStyle(VeloraPressButtonStyle())
        .offset(y: isSelected ? -3 : 0)
        .overlay(alignment: .topTrailing) {
            if isSelected {
                VeloraCheckBadge()
                    .padding(8)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Draft `object-position: 50% 15%`: the visible crop window sits
    /// 15% down the image, so the overflow is shifted up by
    /// 0.35 = 0.5 − 0.15 of the overflow (same hand math as before,
    /// now named so the draft equivalence is visible).
    private func topCropOffset(imageHeight: CGFloat, frameHeight: CGFloat) -> CGFloat {
        (imageHeight - frameHeight) * 0.35
    }

    private func optionArt(size: CGSize) -> some View {
        let art = creationOptionArt(for: option.title)
        return Group {
            if let imageName = art.imageName, let image = UIImage(named: imageName),
               image.size.width > 0, image.size.height > 0 {
                let scale = max(size.width / image.size.width, size.height / image.size.height)
                let height = image.size.height * scale
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * scale, height: height)
                    .offset(y: topCropOffset(imageHeight: height, frameHeight: size.height))
                    .frame(width: size.width, height: size.height)
            } else {
                ZStack {
                    creationFallbackGradients[creationFallbackGradientIndex(for: option.title)]
                    Image(systemName: art.symbol)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                }
                .frame(width: size.width, height: size.height)
            }
        }
        .clipped()
    }
}

private struct CreationSummaryRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
            Spacer()
            (value.isEmpty ? Text("None") : Text(value))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.62))
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 58)
        .background(Color(hex: 0x202023), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct DetailStat: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        VStack(spacing: 4) {
            Text(value)
                .font(VeloraRedesign.display(23, .semibold))
                .foregroundStyle(VeloraRedesign.text)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
            Text(label)
                .font(VeloraRedesign.sans(10, .bold))
                .foregroundStyle(VeloraRedesign.textMuted)
                .tracking(0.8)
                .textCase(.uppercase)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .veloraPanel(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
    }
}

/// Small, account-scoped list data only. Never retain full messages or photo payloads.
private struct ConversationIndex: Sendable {
    struct Request: Equatable, Sendable {
        let account: String?
        let ids: [String]
        let historyRevision: Int
        let inboxRevision: Int
    }

    struct Preview: Sendable {
        let id: Int
        let time: String
        let previewText: String
        let unread: Bool
    }

    var account: String?
    var previews: [String: Preview] = [:]
    var unreadCount = 0
    var isLoading = false

    static func read(_ request: Request, includeLegacy: Bool) async -> ConversationIndex {
        // request.account is the local namespace (real account or
        // guest-local), so signed-out chats list exactly like signed-in.
        guard let account = request.account else { return ConversationIndex() }
        let work = Task.detached(priority: .userInitiated) {
            let prefix = "velora.account.\(account).chatHistory."
            let defaults = UserDefaults.standard
            let decoder = JSONDecoder()
            var result = ConversationIndex(account: account)
            // Stranded histories: chats written under a previous
            // namespace on this device (old guest row / real account
            // before sign-out) must not vanish from 聊过的人. Fall back
            // to the longest stranded thread and copy it into the
            // current namespace so opening the chat shows it too.
            let allKeys = defaults.dictionaryRepresentation().keys
            for id in request.ids {
                if Task.isCancelled { break }
                var bytes = defaults.data(forKey: prefix + id)
                if bytes == nil {
                    let suffix = ".chatHistory." + id
                    var best: Data?
                    for key in allKeys where key.hasPrefix("velora.account.") && key.hasSuffix(suffix) {
                        guard let data = defaults.data(forKey: key) else { continue }
                        if best == nil || data.count > best!.count { best = data }
                    }
                    if let best {
                        bytes = best
                        defaults.set(best, forKey: prefix + id)
                    }
                }
                if bytes == nil, includeLegacy {
                    bytes = defaults.data(forKey: "velora.chatHistory." + id)
                }
                let messages = bytes.flatMap { try? decoder.decode([FigmaChatMessage].self, from: $0) } ?? []
                let (last, unread) = ProactiveInbox.listPreview(messages, account: account, companionID: id)
                guard let last else { continue }
                result.previews[id] = Preview(id: last.id, time: last.time, previewText: last.previewText, unread: unread)
                if unread { result.unreadCount += 1 }
            }
            return result
        }
        return await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }
}

private struct ChatListScreen: View {
    let companions: [CompanionProfile]
    let index: ConversationIndex
    let runtime: VeloraRuntimeState
    let onNavigate: (VeloraScreen) -> Void
    let onSelectCompanion: (CompanionProfile) -> Void

    @State private var pendingDelete: CompanionProfile?
    @State private var showDeleteAlert = false
    @State private var searchText = ""
    @State private var proactive = ProactivePreferencesStore.shared
    @State private var proactiveInbox = ProactiveInbox.shared

    var body: some View {
        VStack(spacing: 0) {
            header
                .contentShape(Rectangle())
                .simultaneousGesture(dismissSearchKeyboard)
            searchField
            VStack(spacing: 0) {
                let rows = activeConversations
                if index.isLoading {
                    ProgressView()
                } else if rows.isEmpty {
                    ScrollView(showsIndicators: false) { conversations }
                } else {
                    conversationList(rows)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(dismissSearchKeyboard)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .task(id: [proactive.account ?? "", proactive.isLegacy ? "legacy" : ""] + (proactive.preferences?.inboxCompanions.map {
            $0.id + ($0.lastMessageAt ?? "")
        } ?? [])) {
            await proactive.refresh()
            if let preferences = proactive.preferences {
                await proactiveInbox.sync(preferences.inboxCompanions, expectedAccount: proactive.account)
            } else if proactive.isLegacy {
                for companion in companions where ProactiveSettingsStore.isEnabled(for: companion.id) {
                    await proactiveInbox.fetch(for: companion.id)
                }
            }
        }
        .alert("Delete this conversation?", isPresented: $showDeleteAlert) {
            Button("Delete", role: .destructive) {
                if let companion = pendingDelete {
                    Task {
                        await runtime.deleteConversation(for: companion)
                    }
                }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("Your chat with \(pendingDelete?.callName ?? "this companion") will be erased, and their memories of you will be cleared on every device.")
        }
    }

    private var dismissSearchKeyboard: some Gesture {
        TapGesture().onEnded {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    /// List (not ScrollView) so rows get native trailing swipe actions.
    private func conversationList(_ rows: [ConversationRow]) -> some View {
        List {
            ForEach(rows) { row in
                let companion = row.profile
                conversationRow(companion, last: row.last)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5.5, leading: 18, bottom: 5.5, trailing: 18))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingDelete = companion
                            showDeleteAlert = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            pendingDelete = companion
                            showDeleteAlert = true
                        } label: {
                            Label("Delete Conversation", systemImage: "trash")
                        }
                    }
            }
            Color.clear
                .frame(height: 90)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Chat")
                    .font(VeloraRedesign.display(25, .semibold))
                    .tracking(1.5)
                    .foregroundStyle(VeloraRedesign.text)
                    .accessibilityAddTraits(.isHeader)
                let unread = index.unreadCount
                if unread > 0 {
                    Text("\(unread) unread")
                        .font(VeloraRedesign.sans(11.5, .medium))
                        .foregroundStyle(VeloraRedesign.textSecondary)
                }
            }
            Spacer()
            VeloraEnergyPill(isPro: runtime.tier == .pro && !runtime.isTrialPro, balance: runtime.coinBalance, onNavigate: onNavigate)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    private var searchField: some View {
        VeloraNativeSearchBar(
            text: $searchText,
            placeholder: String(localized: "Search chats"),
            tint: VeloraRedesign.rose
        )
        .frame(height: 46)
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }

    /// Only show real cached or received messages.
    private struct ConversationRow: Identifiable {
        let profile: CompanionProfile
        let last: ConversationIndex.Preview
        var id: String { profile.id }
    }

    private var activeConversations: [ConversationRow] {
        // Search reads just the in-memory previews and live display names.
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return companions.compactMap { companion -> ConversationRow? in
            guard let last = index.previews[companion.id],
                  query.isEmpty || companion.callName.lowercased().contains(query)
                    || companion.displayName.lowercased().contains(query)
                    || last.previewText.lowercased().contains(query) else { return nil }
            return ConversationRow(profile: companion, last: last)
        }.sorted { $0.last.id > $1.last.id }
    }

    private var conversations: some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 34))
                    .foregroundStyle(VeloraRedesign.textMuted)
                Text("No chats yet")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VeloraRedesign.text)
                Text("Pick someone in Companions and say hi — they'll show up here.")
                    .font(.system(size: 12))
                    .foregroundStyle(VeloraRedesign.textMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 70)
            .padding(.horizontal, 32)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 102)
    }

    private func conversationRow(_ companion: CompanionProfile, last: ConversationIndex.Preview) -> some View {
        let unread = last.unread
        return Button {
            onSelectCompanion(companion)
            onNavigate(.chatconvo)
        } label: {
            HStack(spacing: 13) {
                VeloraEditorialPortrait(companion: companion, size: CGSize(width: 52, height: 52))
                    .veloraAvatar(size: 56)
                    .overlay(alignment: .bottomTrailing) {
                        // AI companions are always reachable — no presence
                        // backend exists, so the draft's online dot is shown
                        // for every row.
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(hex: 0x8FE6B8), Color(hex: 0x35B873)],
                                    startPoint: .top, endPoint: .bottom
                                )
                            )
                            .frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(VeloraRedesign.background, lineWidth: 2.5))
                            .offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(companion.callName)
                            .font(VeloraRedesign.sans(15.5, .heavy))
                            .foregroundStyle(VeloraRedesign.text)
                        // No pin store exists in the app: PINNED is driven by
                        // the existing favorites store (runtime.isSaved) so
                        // the tag only ever marks a companion the user
                        // explicitly saved — never fabricated.
                        if runtime.isSaved(companion) {
                            Text("PINNED")
                                .font(VeloraRedesign.sans(10, .heavy))
                                .tracking(1)
                                .foregroundStyle(VeloraRedesign.champagne)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .overlay(Capsule().stroke(VeloraRedesign.champagne.opacity(0.55), lineWidth: 1))
                        }
                        if unread {
                            Circle()
                                .fill(VeloraRedesign.rose)
                                .frame(width: 7, height: 7)
                                .shadow(color: VeloraRedesign.shadowRose.opacity(0.9), radius: 6, x: 0, y: 0)
                                .accessibilityLabel("Unread proactive messages")
                        }
                        Spacer()
                        Text(last.time)
                            .font(VeloraRedesign.sans(11.5, .bold))
                            .foregroundStyle(VeloraRedesign.textTimestamp)
                    }
                    Text(last.previewText)
                        .font(VeloraRedesign.sans(13.5))
                        .foregroundStyle(VeloraRedesign.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            // Flat row (owner 2026-12-13): flat dark fill + hairline
            // border, no top gloss — the highlight made rows look
            // 3D-raised; the draft is flat.
            .veloraPanel(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay {
                // Unread rows get a rose-gold rim on top of the panel border.
                if unread {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(VeloraRedesign.rose.opacity(0.45), lineWidth: 1)
                }
            }
            // Violet glow normally, rose glow on unread rows — never black.
            .shadow(color: unread ? VeloraRedesign.shadowRose.opacity(0.35) : VeloraRedesign.shadowViolet.opacity(0.25), radius: 12, x: 0, y: 4)
        }
        .buttonStyle(VeloraPressButtonStyle())
    }

}

/// Single source of truth for the tapped-to-enlarge chat image, driven via
/// `.fullScreenCover(item:)` so there is exactly one state variable instead of
/// several that must stay in sync.
/// ChatGPT-style "photo is being taken" placeholder: a soft shimmer
/// sweeping across a rounded frame sized like the incoming portrait.
private struct PhotoGeneratingBubble: View {
    var landscape = false
    @State private var sweep = false

    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(VeloraRedesign.glass)
            .overlay(
                LinearGradient(
                    colors: [.clear, VeloraRedesign.rose.opacity(0.22), .clear],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 150)
                .offset(y: sweep ? 260 : -260)
                .animation(.linear(duration: 1.4).repeatForever(autoreverses: false), value: sweep)
            )
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    ProgressView().tint(.white.opacity(0.55))
                }
            )
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(VeloraRedesign.glassRim))
            .frame(width: landscape ? 300 : 210, height: landscape ? 169 : 373)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onAppear { sweep = true }
    }
}

extension PublicCompanionDTO {
    func catalogProfile(owned: CompanionProfile? = nil) -> CompanionProfile {
        CompanionProfile(
            id: owned?.id ?? (isOfficial ? id : "pub-\(id)"),
            displayName: name, age: age, subtitle: subtitle, relationshipStyle: relationshipStyle,
            personalityTags: tags, hobbies: [], systemPromptProfile: promptProfile, imageName: "avatar_placeholder",
            avatarSource: avatarURL.isEmpty ? .bundledAsset(name: "avatar_placeholder") : .generatedImage(urlString: avatarURL, prompt: ""),
            roomScene: roomScene, voiceId: voiceId, isOfficial: isOfficial,
            isUserCreated: owned != nil, isPremium: false,
            publishState: owned?.publishState ?? .published(creatorDisplayName: creatorDisplayName, publicSlug: id, publishedAt: .distantPast),
            remoteAvatarURL: avatarURL.isEmpty ? nil : avatarURL
        )
    }

    /// A market character opened by ANOTHER user becomes a normal,
    /// chattable profile — the server row carries the full persona.
    var asProfile: CompanionProfile {
        CompanionProfile(
            id: "pub-\(id)",
            displayName: name,
            age: age,
            subtitle: subtitle,
            relationshipStyle: relationshipStyle,
            personalityTags: tags,
            hobbies: [],
            systemPromptProfile: promptProfile,
            imageName: "avatar_placeholder",
            avatarSource: avatarURL.isEmpty
                ? .bundledAsset(name: "avatar_placeholder")
                : .generatedImage(urlString: avatarURL, prompt: ""),
            roomScene: roomScene.isEmpty ? "dim_city_loft" : roomScene,
            voiceId: voiceId.isEmpty ? "Leda" : voiceId,
            isOfficial: isOfficial,
            isUserCreated: false,
            isPremium: false,
            publishState: .published(creatorDisplayName: creatorDisplayName, publicSlug: id, publishedAt: Date())
        )
    }
}

private struct ChatFullscreenImage: Identifiable {
    let id = UUID()
    let content: Content

    enum Content {
        case local(Data)
        case remote(URL)
    }
}

private struct SharedMemoryBanner: View {
    @Query private var items: [StoredMemoryItem]
    let open: () -> Void

    init(namespace: String, open: @escaping () -> Void) {
        self.open = open
        _items = Query(filter: #Predicate<StoredMemoryItem> {
            $0.namespace == namespace && !$0.pendingDeletion
        }, sort: \.updatedAt, order: .reverse)
    }

    private var memory: CompanionMemory? {
        let shared = items.map { CompanionMemory(storedText: $0.text) }.filter { $0.kind != .fact }
        return shared.first { $0.kind == .signal } ?? shared.first
    }

    var body: some View {
        if let memory {
            Button(action: open) {
                HStack(spacing: 6) {
                    Text("She remembers —").foregroundStyle(VeloraPalette.cyan)
                    Text(memory.subject + " · " + memory.value)
                        .foregroundStyle(.white).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(VeloraPalette.cyan)
                }
                .font(.footnote)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.black.opacity(0.48), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .accessibilityIdentifier("chat.shared-memory")
        }
    }
}

private struct FlagshipChatPortrait: View {
    let companion: CompanionProfile
    let photos: [String: String]
    let emotion: String?
    let familiar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { time in
            let hour = Calendar.current.component(.hour, from: time.date)
            let url = FlagshipPortrait.photo(in: photos, emotion: emotion, localHour: hour, hasRelationship: familiar)
            ZStack {
                CompanionImage(companion: companion)
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? nil : .easeInOut(duration: 0.4))) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill().transition(.opacity)
                        }
                    }
                    .id(url)
                }
            }
            .scaleEffect(!reduceMotion && breathing ? 1.015 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 4).repeatForever(autoreverses: true), value: breathing)
            .onAppear { breathing = true }
        }
    }
}

private struct ChatConvoScreen: View {
    @State private var portraitEmotion: String?

    private var emotionPhotos: [String: String] {
        guard let role = companion.flagship else { return [:] }
        let catalog = runtime.visibleCatalogRoles?.map(\.companion) ?? runtime.publicCompanions
        return catalog.first { FlagshipRole(catalogID: $0.id) == role }?.emotionPhotos ?? [:]
    }
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    @State private var showingMemories = false
    @State private var storyPilot = SharedStoryPilot.shared
    let showProactiveExplanation: Bool
    let allowsChat: Bool
    let onNavigate: (VeloraScreen) -> Void
    let onBack: () -> Void
    let onSuccessfulUserMessage: (String?, ProactiveCompletedTurn) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var inputText = ""
    @State private var playingVoice = false
    @State private var speechRecognizer = SpeechRecognizer()
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingImageData: Data?
    @State private var fullscreenChatImage: ChatFullscreenImage?
    @State private var savedToPhotosToast = false
    @FocusState private var isMessageFieldFocused: Bool
    @State private var isComposerKeyboardVisible = false
    @State private var shareItem: ShareItem?
    @State private var replyTask: Task<Void, Never>?
    @State private var speakingMessageId: Int?
    @State private var messages: [FigmaChatMessage] = []
    // One-time "allowance used up, playback now costs Energy" confirmation:
    // asked on the first charged playback of this chat session, then charges
    // silently (the bubble price tag keeps the cost visible).
    @State private var showVoiceChargeAlert = false
    @State private var showMicExplanation = false
    @State private var voiceChargeConfirmed = false
    @State private var pendingVoiceText: String?
    @State private var pendingVoiceMessageId: Int?
    @State private var loadedCompanionId: String?

    // History is loaded HERE, before SwiftUI's first layout pass — combined
    // with every row knowing its final height up front, the screen's very
    // first frame is the finished thread pinned to the newest message
    // (WeChat-style entry, owner request 2026-07-18). Loading in `.task`
    // instead paints an empty first frame and visibly settles afterwards.
    init(
        companion: CompanionProfile,
        runtime: VeloraRuntimeState,
        showProactiveExplanation: Bool,
        allowsChat: Bool,
        onNavigate: @escaping (VeloraScreen) -> Void,
        onBack: @escaping () -> Void,
        onSuccessfulUserMessage: @escaping (String?, ProactiveCompletedTurn) -> Void
    ) {
        self.companion = companion
        self.runtime = runtime
        self.showProactiveExplanation = showProactiveExplanation
        self.allowsChat = allowsChat
        self.onNavigate = onNavigate
        self.onBack = onBack
        self.onSuccessfulUserMessage = onSuccessfulUserMessage
        _messages = State(initialValue: Self.entryHistory(for: companion, runtime: runtime, includesGreeting: allowsChat))
        _loadedCompanionId = State(initialValue: companion.id)
    }

    /// History exactly as the first frame should show it: transient shimmer
    /// placeholders dropped, and photo bubbles missing their stored aspect
    /// (legacy saves) get it derived from the embedded image data so their
    /// height is final before layout.
    private static func entryHistory(for companion: CompanionProfile, runtime: VeloraRuntimeState, includesGreeting: Bool) -> [FigmaChatMessage] {
        runtime.loadChatMessages(for: companion, includesGreeting: includesGreeting).compactMap { message in
            if case .generatingPhoto = message.kind { return nil }
            guard message.photoAspect == nil,
                  case .photo(_, _, let urlString) = message.kind else { return message }
            var updated = message
            updated.photoAspect = storedImageAspect(urlString)
            return updated
        }
    }

    /// Pixel aspect of an embedded data-URL image, read from the header
    /// only (no full decode) — cheap enough for entry-time use.
    private static func storedImageAspect(_ urlString: String?) -> Double? {
        guard let urlString, urlString.hasPrefix("data:"),
              let comma = urlString.firstIndex(of: ","),
              let data = Data(
                  base64Encoded: String(urlString[urlString.index(after: comma)...]),
                  options: .ignoreUnknownCharacters
              ),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              height > 0 else { return nil }
        return width / height
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .dismissKeyboardOnTap()
            if allowsChat, companion.flagship != nil, let scope = AccountLocalCache.memoryNamespace(for: companion) {
                SharedMemoryBanner(namespace: scope) {
                    isMessageFieldFocused = false
                    showingMemories = true
                }
                .id(scope)
            }
            if showProactiveExplanation {
                ProactiveIntroduction(companionID: companion.id)
            }
            messageList
                .dismissKeyboardOnTap()
            if allowsChat {
                inputBar
            } else {
                Text("Only chat history is available for this companion.")
                    .font(.system(size: 12))
                    .foregroundStyle(VeloraRedesign.textMuted)
                    .padding(12)
            }
        }
        // Companion photo full-screen behind the thread — restored
        // 2026-12-11 (owner: photo background feels closer than flat
        // colour). Original pre-redesign recipe (fba04f5): photo attached
        // as `.background` so `.ignoresSafeArea()` reaches the true screen
        // edges without dragging header/messageList/inputBar along, with a
        // flat black 0.28 scrim for text legibility.
        .background {
            ZStack {
                Group {
                    if allowsChat, companion.flagship != nil, !emotionPhotos.isEmpty {
                        FlagshipChatPortrait(companion: companion, photos: emotionPhotos, emotion: portraitEmotion,
                                             familiar: messages.contains { $0.fromUser && $0.didCompleteUserTurn != false })
                    } else {
                        CompanionImage(companion: companion)
                    }
                }
                .frame(width: UIScreen.main.bounds.width, height: UIScreen.main.bounds.height)
                .clipped()
                Color.black.opacity(0.28)
            }
            .ignoresSafeArea()
        }
        .task(id: companion.id) {
            // `init` already loaded this companion's history for the first
            // frame — reloading here would re-assign the array mid-entry.
            // Refetch only when this same screen instance is switched to a
            // different companion.
            if loadedCompanionId != companion.id {
                messages = Self.entryHistory(for: companion, runtime: runtime, includesGreeting: allowsChat)
                loadedCompanionId = companion.id
            }
            if allowsChat {
                storyPilot.observe(companion, account: AccountLocalCache.localNamespaceID)
                CompanionMemorySync.shared.refresh(companion.id)
            }
            VeloraAnalytics.companionChatStarted(id: companion.id, name: companion.name)
            VeloraAnalytics.screenViewed("chat_convo")
            if scenePhase == .active { ProactiveInbox.shared.markOpened(companion.id) }
            await ProactiveInbox.shared.fetch(for: companion.id)
            if !Task.isCancelled, scenePhase == .active { ProactiveInbox.shared.markOpened(companion.id) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if allowsChat {
                    storyPilot.observe(companion, account: AccountLocalCache.localNamespaceID)
                    CompanionMemorySync.shared.refresh(companion.id)
                }
                ProactiveInbox.shared.markOpened(companion.id)
                Task { await ProactiveInbox.shared.fetch(for: companion.id) }
            }
        }
        .onDisappear {
            replyTask?.cancel()
            // Leaving mid-dictation would otherwise strand the session in
            // record mode, which quietly halves playback volume everywhere
            // else in the app.
            if speechRecognizer.isListening {
                speechRecognizer.stopListening()
                DictationAudioSession.end()
            }
        }
        .onChange(of: speechRecognizer.transcript) { _, newValue in
            guard speechRecognizer.isListening, !newValue.isEmpty else { return }
            inputText = newValue
        }
        .onChange(of: selectedPhotoItem) { _, newValue in
            guard let newValue else { return }
            Task { await handleSelectedPhoto(newValue) }
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: item.items)
        }
        .sheet(isPresented: $showingMemories) {
            MemoryCenterScreen(companion: companion, namespace: AccountLocalCache.memoryNamespace(for: companion),
                               onBack: { showingMemories = false })
        }
        .fullScreenCover(item: $fullscreenChatImage) { item in
            chatImageFullscreenViewer(for: item)
        }
        .alert(String(localized: "Use your microphone?"), isPresented: $showMicExplanation) {
            Button(String(localized: "Continue")) {
                UserDefaults.standard.set(true, forKey: "velora.micUseExplained")
                startDictation()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Velora records only while voice input is on, to turn your speech into chat text. Recording stops when you tap the waveform button or leave this chat."))
        }
        .alert("Voice allowance used up", isPresented: $showVoiceChargeAlert) {
            Button("Play · \(runtime.voicePlaybackPrice()) Energy") {
                voiceChargeConfirmed = true
                if let text = pendingVoiceText, let id = pendingVoiceMessageId {
                    startVoicePlayback(text, messageId: id)
                }
                pendingVoiceText = nil
                pendingVoiceMessageId = nil
            }
            Button("Cancel", role: .cancel) {
                pendingVoiceText = nil
                pendingVoiceMessageId = nil
            }
        } message: {
            Text("Your plan's monthly voice allowance is used up. Each playback now costs \(runtime.voicePlaybackPrice()) Energy.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .didReceiveProactiveMessage)) { notification in
            guard let companionId = notification.userInfo?["companion_id"] as? String,
                  companionId == companion.id else { return }
            messages = ProactiveInbox.shared.merge(messages, for: companion.id)
            if scenePhase == .active { ProactiveInbox.shared.markOpened(companion.id) }
        }
    }

    private var header: some View {
        HStack(spacing: 11) {
            VeloraBackButton(action: onBack)
            // Avatar opens the character card (owner request 2026-07-28).
            Button { onNavigate(.detail) } label: {
                VeloraEditorialPortrait(companion: companion, size: CGSize(width: 44, height: 44))
                    .veloraAvatar(size: 48)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(companion.callName))
            .disabled(!allowsChat)
            VStack(alignment: .leading, spacing: 3) {
                // Name taps through to the card too — the avatar alone is a
                // small target next to it.
                Button { onNavigate(.detail) } label: {
                    Text(companion.callName)
                        .font(VeloraRedesign.display(25, .semibold))
                        .foregroundStyle(VeloraRedesign.text)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(!allowsChat)
                if allowsChat { energyBalancePill }
            }
            Spacer()
            // Live entry hidden here on purpose (owner call 2026-07-16): Live
            // is one standalone anime host unrelated to this companion — it
            // comes back per-companion once each profile can carry its own
            // Live2D model. Until then the voice call sits in its slot.
            if allowsChat {
                Button { showingMemories = true } label: {
                    VeloraHeaderIcon(symbol: "book")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("What they remember"))
                .accessibilityIdentifier("chat.memories")
                Button(action: { onNavigate(.voiceCall) }) {
                    VeloraHeaderIcon(symbol: "phone")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Call")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
    }

    /// Energy balance pill under the companion's name — the chat screen is
    /// where Energy gets spent (voice, selfies), so the balance and the
    /// top-up entry live right where the spending happens. Replaces the old
    /// decorative "remembers you" line (owner decision 2026-07-16). Cyan to
    /// match the Energy branding used in the store and Me page.
    private var energyBalancePill: some View {
        // Same routing rule as the top-bar pill (fix 2026-12-10 #8).
        Button { onNavigate(runtime.tier == .pro && !runtime.isTrialPro ? .creditsStore : .paywall) } label: {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 10))
                Text("\(runtime.coinBalance)")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(VeloraPalette.cyan)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(VeloraPalette.cyan.opacity(0.15), in: Capsule())
            .overlay(Capsule().stroke(VeloraPalette.cyan.opacity(0.30)))
        }
        .buttonStyle(.plain)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 12) {
                    ForEach(messages) { message in
                        chatMessage(message)
                        if message.vivienneStoryEvent == "invitation" {
                            storyInvitation(.proactive)
                        }
                    }
                    if !messages.contains(where: { $0.vivienneStoryEvent == "invitation" }) {
                        storyInvitation(.chat)
                    }
                    remoteInvitation
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 12)
            }
            // Messages don't hard-clip at the header line — the top ~44pt of
            // the list fades out gradually, so bubbles dissolve as they
            // scroll under the header (owner request 2026-07-18).
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, .black],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 44)
                    Rectangle().fill(.black)
                }
            }
            // Keeps the view pinned to the newest message from first layout
            // THROUGH late content growth (history load, async photo bubbles
            // inflating from their 200pt placeholders) — but only while the
            // scroll view has never been scrolled programmatically or by the
            // user. Any proxy.scrollTo before the photos finish loading
            // permanently disables that pinning and strands the view
            // mid-list (owner regression report 2026-07-18), so entry must
            // issue NO scrollTo at all.
            .defaultScrollAnchor(.bottom)
            // Initial history load (0 → N) is handled by defaultScrollAnchor
            // and must NOT scroll here; only genuinely new messages re-pin,
            // covering the case where the user had scrolled up to read.
            .onChange(of: messages.count) { oldCount, _ in
                guard oldCount > 0 else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            // Keyboard appearing shrinks the viewport but fires no message
            // change — without this the newest messages sit hidden behind
            // the keyboard. Scroll immediately (viewport already resizing)
            // and once more after the keyboard animation lands, so the last
            // message is always pinned above the keyboard.
            .onChange(of: isMessageFieldFocused) { _, focused in
                guard focused else { return }
                proxy.scrollTo("bottom", anchor: .bottom)
                Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    // One current invitation, independent of previously delivered chat bubbles.
    @ViewBuilder
    private var remoteInvitation: some View {
        let account = AccountLocalCache.localNamespaceID
        if allowsChat, let role = companion.flagship,
           storyPilot.hasFinished(role, account: account) || runtime.hasCompletedTextChat(for: companion) {
            RemoteSpaceEpisodeSection(
                companion: companion, account: account, inChat: true,
                spacePresented: runtime.presentedSpace != nil
            ) { summary, owner in
                isMessageFieldFocused = false
                runtime.openRemoteSpace(companion, account: owner, summary: summary)
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func storyInvitation(_ entry: SharedStoryPilot.Entry) -> some View {
        // Story state is local (guest-local signed out, merged at
        // sign-in), so the invitation does not require an account.
        let account = AccountLocalCache.localNamespaceID
        if allowsChat, let role = companion.flagship, storyPilot.canPlay(companion, account: account),
           !(role == .vivienne && storyPilot.hasFinished(role, account: account)),
           entry == .proactive || runtime.hasCompletedTextChat(for: companion) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    isMessageFieldFocused = false
                    runtime.openSpace(companion, account: account, entry: entry)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(role.script.title).font(.subheadline.bold())
                        if entry == .chat {
                            Text(role.script.invitation).font(.footnote)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier(role.screenID + ".inbox")
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func chatMessage(_ message: FigmaChatMessage) -> some View {
        switch message.kind {
        case .text(let text):
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: message.fromUser ? .trailing : .leading, spacing: 2) {
                    textBubble(message: message, text: text)
                    Text(message.time)
                        .font(.system(size: 10))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .padding(.horizontal, 4)
                }
                .frame(maxWidth: UIScreen.main.bounds.width * 0.75, alignment: message.fromUser ? .trailing : .leading)
            }
            .frame(maxWidth: .infinity, alignment: message.fromUser ? .trailing : .leading)
        case .generatingPhoto(let landscape):
            HStack(alignment: .bottom, spacing: 0) {
                PhotoGeneratingBubble(landscape: landscape)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .photo(let unlocked, let caption, let imageUrl):
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    ZStack {
                        if unlocked {
                            if let imageUrl, let url = URL(string: imageUrl) {
                                // The bubble's final frame is known BEFORE the
                                // image data loads (stored aspect; 210×373 /
                                // 300×169 match PhotoGeneratingBubble), so
                                // loading/failure/success all occupy identical
                                // space and nothing in the thread ever shifts.
                                let reserved: CGSize? = message.photoAspect.map { aspect in
                                    aspect >= 1
                                        ? CGSize(width: 300, height: (300 / aspect).rounded())
                                        : CGSize(width: (373 * aspect).rounded(), height: 373)
                                }
                                AsyncImage(url: url) { phase in
                                    switch phase {
                                    case .success(let image):
                                        if let reserved {
                                            image
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: reserved.width, height: reserved.height)
                                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                                .onTapGesture {
                                                    fullscreenChatImage = ChatFullscreenImage(content: .remote(url))
                                                }
                                        } else {
                                            // clip BEFORE the outer frame: a flexible
                                            // max-frame is wider than the fitted image,
                                            // so clipping after it rounds invisible
                                            // empty corners (owner bug 2026-07-17).
                                            image
                                                .resizable()
                                                .scaledToFit()
                                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                                .onTapGesture {
                                                    fullscreenChatImage = ChatFullscreenImage(content: .remote(url))
                                                }
                                                .frame(maxWidth: 300, maxHeight: 373, alignment: .leading)
                                        }
                                    case .failure:
                                        Image(systemName: "photo")
                                            .font(.system(size: 32))
                                            .foregroundStyle(VeloraRedesign.textMuted)
                                            .frame(width: reserved?.width ?? 200, height: reserved?.height ?? 200)
                                            .background(VeloraRedesign.rose.opacity(0.08))
                                    default:
                                        ProgressView()
                                            .frame(width: reserved?.width ?? 200, height: reserved?.height ?? 200)
                                            .background(VeloraRedesign.rose.opacity(0.08))
                                    }
                                }
                            } else {
                                Image("velora_chat_photo")
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(maxWidth: 220, maxHeight: 280)
                            }
                            if !caption.isEmpty {
                                VStack {
                                    Spacer()
                                    Text(caption)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.white.opacity(0.80))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(LinearGradient(colors: [.black.opacity(0.70), .clear], startPoint: .bottom, endPoint: .top))
                                }
                            }
                        } else {
                            VStack(spacing: 8) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(VeloraRedesign.rose)
                                    .frame(width: 40, height: 40)
                                    .background(VeloraRedesign.rose.opacity(0.25), in: Circle())
                                Text(caption)
                                    .font(.system(size: 11))
                                    .foregroundStyle(VeloraRedesign.text.opacity(0.75))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 12)
                                Button("Unlock") {
                                    Task {
                                        await runtime.generateCompanionImage(for: companion, quality: .standard)
                                    }
                                }
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(VeloraRedesign.ctaText)
                                    .padding(.horizontal, 16)
                                    .frame(height: 30)
                                    .background(
                                        Capsule()
                                            .fill(VeloraRedesign.ctaGradient)
                                    )
                                    .shadow(color: VeloraRedesign.shadowRose.opacity(0.4), radius: 8, x: 0, y: 3)
                            }
                            .frame(width: 200, height: 200)
                            .background(VeloraRedesign.rose.opacity(0.12))
                            .overlay(FigmaChatBubbleShape(fromUser: false).stroke(VeloraRedesign.rose.opacity(0.30)))
                        }
                    }
                    .clipShape(FigmaChatBubbleShape(fromUser: false))
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = caption
                        } label: {
                            Label("Copy Caption", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) {
                            deleteMessage(message)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    Text(message.time)
                        .font(.system(size: 10))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .voice(let duration):
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        Button {
                            playingVoice.toggle()
                            if playingVoice {
                                Task {
                                    await runtime.speak("I have something special for tonight.", companion: companion)
                                    playingVoice = false
                                }
                            }
                        } label: {
                            Image(systemName: playingVoice ? "stop.fill" : "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(VeloraRedesign.ctaText)
                                .frame(width: 32, height: 32)
                                .background(
                                    Circle()
                                        .fill(VeloraRedesign.ctaGradient)
                                )
                                .shadow(color: VeloraRedesign.shadowRose.opacity(0.4), radius: 8, x: 0, y: 3)
                        }
                        .buttonStyle(.plain)
                        HStack(alignment: .bottom, spacing: 2) {
                            ForEach(Array([3,5,7,5,8,4,6,5,9,6,4,7,3,5,6].enumerated()), id: \.offset) { item in
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(item.offset < 7 && playingVoice ? VeloraRedesign.rose : Color.white.opacity(0.35))
                                    .frame(width: 2.5, height: CGFloat(item.element * 2))
                            }
                        }
                        Text(duration)
                            .font(.system(size: 11))
                            .foregroundStyle(VeloraRedesign.textMuted)
                        Image(systemName: "headphones")
                            .font(.system(size: 13))
                            .foregroundStyle(VeloraRedesign.rose)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minWidth: 180)
                    .background(VeloraChatBubbleSurface(fromUser: false, dark: true))
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = message.textContent
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        Button(role: .destructive) {
                            deleteMessage(message)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    Text(message.time)
                        .font(.system(size: 10))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .userImage(let data, let caption):
            HStack(alignment: .bottom, spacing: 0) {
                VStack(alignment: .trailing, spacing: 4) {
                    if let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 220, maxHeight: 280)
                            .clipShape(FigmaChatBubbleShape(fromUser: true))
                            .overlay(FigmaChatBubbleShape(fromUser: true).stroke(Color.white.opacity(0.10)))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                fullscreenChatImage = ChatFullscreenImage(content: .local(data))
                            }
                    } else {
                        Text("Image unavailable")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .frame(width: 200, height: 120)
                            .background(VeloraRedesign.rose.opacity(0.18), in: FigmaChatBubbleShape(fromUser: true))
                    }
                    if !caption.isEmpty {
                        Text(caption)
                            .font(.system(size: 12))
                            .foregroundStyle(VeloraChatBubbleSurface.userText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(VeloraChatBubbleSurface(fromUser: true))
                    }
                    Text(message.time)
                        .font(.system(size: 10))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .padding(.horizontal, 4)
                }
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = message.textContent
                    } label: {
                        Label("Copy Caption", systemImage: "doc.on.doc")
                    }
                    Button(role: .destructive) {
                        deleteMessage(message)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func textBubble(message: FigmaChatMessage, text: String) -> some View {
        Group {
            if message.fromUser {
                Text(text)
                    .font(VeloraRedesign.sans(14.5, .semibold))
                    .lineSpacing(4)
                    .foregroundStyle(VeloraChatBubbleSurface.userText)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Text(text.isEmpty ? "..." : text)
                        .font(VeloraRedesign.sans(14.5))
                        .lineSpacing(4)
                        .foregroundStyle(VeloraRedesign.text.opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            playBubbleText(text, messageId: message.id)
                        } label: {
                            Image(systemName: speakingMessageId == message.id ? "speaker.wave.2.fill" : "speaker.wave.2")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(speakingMessageId == message.id ? VeloraRedesign.rose : Color.white.opacity(0.72))
                                .glassCircleButton(size: 26)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(VeloraChatBubbleSurface(fromUser: message.fromUser, dark: !message.fromUser))
        // Energy price tag on the bubble's top-left corner (owner spec
        // 2026-07-16): always visible on voice-playable AI bubbles so the
        // playback value is communicated up front; the first actually-charged
        // playback additionally confirms via alert before spending.
        .overlay(alignment: .topLeading) {
            if !message.fromUser,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 2) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7))
                    Text("\(runtime.voicePlaybackPrice())")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(VeloraPalette.cyan)
                .padding(.horizontal, 6)
                .frame(height: 16)
                .background(Color(hex: 0x1c1c1f), in: Capsule())
                .overlay(Capsule().stroke(VeloraPalette.cyan.opacity(0.35)))
                .offset(x: 6, y: -8)
            }
        }
        .contextMenu {
            Button {
                UIPasteboard.general.string = text
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            if message.fromUser {
                Button {
                    editMessage(message)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
            } else {
                Button {
                    shareItem = ShareItem(items: [text])
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button {
                    regenerate(from: message)
                } label: {
                    Label("Regenerate", systemImage: "arrow.clockwise")
                }
            }
            Button(role: .destructive) {
                deleteMessage(message)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func playBubbleText(_ text: String, messageId: Int) {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return }
        // Never charge silently: the first time a playback would cost Energy
        // (allowance exhausted), stop and ask once before proceeding.
        if runtime.voicePlaybackCharge() != nil, !voiceChargeConfirmed {
            pendingVoiceText = cleanText
            pendingVoiceMessageId = messageId
            showVoiceChargeAlert = true
            return
        }
        startVoicePlayback(cleanText, messageId: messageId)
    }

    private func startVoicePlayback(_ text: String, messageId: Int) {
        speakingMessageId = messageId
        Task {
            await runtime.previewVoice(companion.voiceId, text: text)
            await MainActor.run {
                if speakingMessageId == messageId {
                    speakingMessageId = nil
                }
            }
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if speechRecognizer.isListening {
                Button(action: toggleVoiceInput) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 9, height: 9)
                        Text("Listening…")
                            .font(.footnote.weight(.semibold))
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 17))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .accessibilityLabel(Text("Listening…"))
                .accessibilityHint(Text("Stops voice input"))
            }
            if let pendingImageData, let previewImage = UIImage(data: pendingImageData) {
                HStack(spacing: 8) {
                    Image(uiImage: previewImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.12)))
                    Text("Photo ready to send")
                        .font(.system(size: 12))
                        .foregroundStyle(VeloraRedesign.textMuted)
                    Spacer()
                    Button {
                        self.pendingImageData = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(VeloraRedesign.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }
            HStack(alignment: .center, spacing: 8) {
                if showsIdleComposerControls {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Image(systemName: "plus")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .modifier(VeloraControlGlass(cornerRadius: 22))
                    .accessibilityLabel("Attach photo")
                    .transition(composerControlTransition)
                }
                composerCapsule
            }
            .padding(.horizontal, 16)
            .animation(composerAnimation, value: showsIdleComposerControls)
            .animation(composerAnimation, value: canSend)
            .animation(composerAnimation, value: runtime.isStreaming)
            .animation(composerAnimation, value: speechRecognizer.isListening)
            .animation(composerAnimation, value: inputText)
        }
        .padding(.vertical, 8)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { notification in
            guard notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false else { return }
            isComposerKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { notification in
            guard notification.userInfo?[UIResponder.keyboardIsLocalUserInfoKey] as? Bool != false else { return }
            isComposerKeyboardVisible = false
        }
    }

    // Split into subviews on purpose: the single-expression version made
    // the type checker fail to produce a diagnostic at the glass modifier
    // (simulator builds 2026-12-21, three rounds).
    private var composerCapsule: some View {
        HStack(alignment: .bottom, spacing: 8) {
            composerTextField
            if runtime.isStreaming || canSend {
                composerSendButton
                    .transition(composerControlTransition)
            } else if showsIdleComposerControls && !speechRecognizer.isListening {
                composerMicButton
                    .transition(composerControlTransition)
            }
        }
        .modifier(ComposerSurface())
    }

    private var composerTextField: some View {
        ComposerTextField(name: companion.callName, text: $inputText)
            .focused($isMessageFieldFocused)
    }

    private var composerSendButton: some View {
        Button {
            if runtime.isStreaming {
                stopReply()
            } else {
                sendMessage()
            }
        } label: {
            ComposerSendIcon(symbol: composerSendIcon)
        }
        .buttonStyle(VeloraPressButtonStyle())
        .accessibilityLabel(Text(composerSendLabel))
    }

    private var composerSendIcon: String {
        runtime.isStreaming ? "stop.fill" : "arrow.up"
    }

    private var composerSendLabel: LocalizedStringKey {
        runtime.isStreaming ? "Stop response" : "Send"
    }

    private var composerMicButton: some View {
        Button(action: toggleVoiceInput) {
            Image(systemName: "mic")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(VeloraPressButtonStyle())
        .accessibilityLabel(Text("Voice input"))
    }

    private var canSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pendingImageData != nil
    }

    private var showsIdleComposerControls: Bool {
        !isComposerKeyboardVisible && !canSend
    }

    private var composerAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    private var composerControlTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.9))
    }

    private func editMessage(_ message: FigmaChatMessage) {
        guard message.fromUser else { return }
        inputText = message.textContent
        deleteMessage(message)
    }

    private func deleteMessage(_ message: FigmaChatMessage) {
        messages.removeAll { $0.id == message.id }
        runtime.saveChatMessages(messages, for: companion)
    }

    private func toggleVoiceInput() {
        if speechRecognizer.isListening {
            speechRecognizer.stopListening()
            DictationAudioSession.end()
            return
        }
        // First use: explain what the microphone is for BEFORE the system
        // permission prompts, once only (batch 3 adjustment). The
        // third-party AI consent gate already disclosed that voice is
        // processed by AI services; this covers the recording itself.
        if !UserDefaults.standard.bool(forKey: "velora.micUseExplained") {
            showMicExplanation = true
            return
        }
        startDictation()
    }

    private func startDictation() {
        Task {
            let granted = await speechRecognizer.requestPermissions()
            guard granted else { return }
            // The app launches in .playback — playback only, no input — and the
            // chat screen never switched it, so the recogniser had no mic to
            // open and the button appeared dead (owner report 2026-07-28). The
            // call screens have always done this via CallAudioSession; only
            // dictation was missed.
            DictationAudioSession.begin()
            speechRecognizer.setListeningEnabled(true)
            speechRecognizer.onUtteranceComplete = { text in
                inputText = text
                speechRecognizer.stopListening()
                DictationAudioSession.end()
            }
            speechRecognizer.startListening()
        }
    }

    private func chatImageFullscreenViewer(for item: ChatFullscreenImage) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .onTapGesture {
                    fullscreenChatImage = nil
                }

            ZoomableAvatarImage {
                switch item.content {
                case .local(let data):
                    if let uiImage = UIImage(data: data) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(systemName: "photo")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                case .remote(let url):
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFit()
                        case .failure:
                            Image(systemName: "photo")
                                .font(.system(size: 40))
                                .foregroundStyle(.white.opacity(0.6))
                        default:
                            ProgressView().tint(.white)
                        }
                    }
                }
            }

            // Owner spec 2026-07-17: edge-to-edge image, close top-LEFT,
            // download top-RIGHT, both on liquid glass.
            VStack {
                HStack {
                    Button {
                        fullscreenChatImage = nil
                    } label: {
                        VeloraHeaderIcon(symbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        downloadFullscreenImage(item)
                    } label: {
                        VeloraHeaderIcon(symbol: savedToPhotosToast ? "checkmark" : "arrow.down")
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                Spacer()
                if savedToPhotosToast {
                    Text("Saved to Photos")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.60), in: Capsule())
                        .padding(.bottom, 40)
                        .transition(.opacity)
                }
            }
        }
    }

    private func downloadFullscreenImage(_ item: ChatFullscreenImage) {
        Task {
            var data: Data?
            switch item.content {
            case .local(let d): data = d
            case .remote(let url):
                if url.isFileURL || url.scheme == "data" {
                    data = try? Data(contentsOf: url)
                } else {
                    data = try? await URLSession.shared.data(from: url).0
                }
            }
            guard let data, let image = UIImage(data: data) else { return }
            UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            withAnimation { savedToPhotosToast = true }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation { savedToPhotosToast = false }
        }
    }

    private func handleSelectedPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhotoItem = nil }
        guard let rawData = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: rawData) else { return }
        let resized = Self.resizedForUpload(image, maxDimension: 1024)
        pendingImageData = resized.jpegData(compressionQuality: 0.82) ?? rawData
    }

    private static func resizedForUpload(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longestEdge = max(image.size.width, image.size.height)
        guard longestEdge > maxDimension else { return image }
        let scale = maxDimension / longestEdge
        let newSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // Same screen-scale trap as avatarReferenceB64: without scale = 1 the
        // 1024 cap renders at 3072px and the upload blows past the gateway's
        // 1MB body cap.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private func stopReply() {
        replyTask?.cancel()
        replyTask = nil
        runtime.isStreaming = false
        if let last = messages.last, !last.fromUser, last.textContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            messages.removeLast()
            runtime.saveChatMessages(messages, for: companion)
        }
    }

    private func regenerate(from message: FigmaChatMessage) {
        guard !message.fromUser, message.isVivienneStoryEcho != true, message.vivienneStoryEvent == nil else { return }
        let startIndex = messages.firstIndex { $0.id == message.id } ?? messages.endIndex
        let priorMessages = Array(messages[..<startIndex])
        guard let lastUserMessage = priorMessages.last(where: { $0.fromUser }),
              case .text(let userText) = lastUserMessage.kind else { return }
        messages.removeAll { $0.id == message.id }
        runtime.saveChatMessages(messages, for: companion)
        streamAssistantReply(previousMessages: priorMessages.filter { $0.id != message.id }, userText: userText)
    }

    private func sendMessage() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let imageData = pendingImageData
        guard !text.isEmpty || imageData != nil, !runtime.isStreaming else { return }
        let account = BackendAuth.sessionUserID
        let turnID = UUID()
        let displayedMessageID = messages.reversed()
            .prefix { !($0.fromUser && $0.didCompleteUserTurn != false) }
            .compactMap(\.proactiveMessageID).first
        let replyToMessageID = displayedMessageID.flatMap { ProactiveInbox.shared.recentReplyTarget($0, for: companion.id) }

        VeloraAnalytics.messageSent(companionId: companion.id, characterCount: text.count)

        let previousMessages = messages
        let userId = max(FigmaChatMessage.nextId(), (messages.last?.id ?? 0) + 1)
        let assistantId = userId + 1
        // Resolve the scripted turn before the normal chat allowance check.
        let owner = AccountLocalCache.localNamespaceID
        let submittedAt = Date.now
        let prompted = replyToMessageID != nil
        let freeEcho = imageData == nil
            ? storyPilot.takeEcho(for: text, companion: companion, account: owner)
            : nil
        let userKind: FigmaChatMessage.Kind = imageData.map { .userImage(data: $0, caption: text) } ?? .text(text)
        messages.append(FigmaChatMessage(id: userId, fromUser: true, kind: userKind, time: FigmaChatMessage.currentTimeString(),
                                         didCompleteUserTurn: freeEcho != nil, isVivienneStoryEcho: freeEcho == nil ? nil : true))
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(freeEcho ?? ""),
                                         time: FigmaChatMessage.currentTimeString(), isVivienneStoryEcho: freeEcho == nil ? nil : true))
        runtime.saveChatMessages(messages, for: companion)
        inputText = ""
        pendingImageData = nil
        // Dictation keeps its last transcript and the recogniser keeps
        // running, so the next transcript update wrote the just-sent sentence
        // straight back into the cleared field (owner report 2026-07-28).
        // Sending ends the dictation turn.
        if speechRecognizer.isListening {
            speechRecognizer.stopListening()
            DictationAudioSession.end()
        }
        speechRecognizer.transcript = ""
        if freeEcho != nil {
            VeloraAnalytics.chatCompleted(kind: "story_echo", prompted: prompted, guest: account == nil)
            if companion.flagship == .vivienne {
                storyPilot.updateLine(account: owner) { $0.chat(at: submittedAt, prompted: prompted) }
            }
            return
        }

        replyTask = Task {
            var rawReply = ""
            let sent = await runtime.streamReply(companion: companion, messages: previousMessages, userText: text, imageData: imageData) { delta in
                rawReply += delta
                appendAssistantDelta(delta, to: assistantId, account: account)
            }
            guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
            let replyText = EmotionTags.strip(PhotoTag.strip(rawReply)).trimmingCharacters(in: .whitespacesAndNewlines)
            if sent && !replyText.isEmpty {
                VeloraAnalytics.chatCompleted(kind: imageData == nil ? "text" : "image", prompted: prompted, guest: account == nil)
                if let index = messages.firstIndex(where: { $0.id == assistantId }) {
                    messages[index].syncIncomplete = false
                }
                completeProactiveTurn(id: turnID, userMessageID: userId, userText: text, assistantText: replyText, replyToMessageID: replyToMessageID, account: account)
                if companion.flagship != nil {
                    portraitEmotion = EmotionTags.extractLast(from: rawReply).emotion
                }
                storyPilot.normalChatCompleted(companion: companion, account: owner)
                if companion.flagship == .vivienne, imageData == nil, !text.isEmpty {
                    storyPilot.updateLine(account: owner) { $0.chat(at: submittedAt, prompted: prompted) }
                }
            }
            // Also cover the case where the request reported success but the
            // reply text came back empty (e.g. provider returned an empty
            // completion) — without this, the placeholder bubble is left
            // showing "..." forever since only the failure path replaced it.
            if let index = messages.firstIndex(where: { $0.id == assistantId }), messages[index].textContent.isEmpty {
                messages[index] = FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(runtime.statusMessage ?? "I couldn't reply just now."), time: FigmaChatMessage.currentTimeString(), syncIncomplete: true)
                runtime.saveChatMessages(messages, for: companion, expectedAccount: .some(account))
            }
            let deliveredPhoto = await deliverRequestedPhoto(from: rawReply, requestedBy: text, account: account)
            if sent && replyText.isEmpty && deliveredPhoto && !Task.isCancelled && AccountLocalCache.isStillCurrent(account) {
                VeloraAnalytics.chatCompleted(kind: "photo", prompted: prompted, guest: account == nil)
                completeProactiveTurn(id: turnID, userMessageID: userId, userText: text, assistantText: nil, replyToMessageID: replyToMessageID, account: account)
            }
            replyTask = nil
        }
    }

    private func completeProactiveTurn(
        id: UUID, userMessageID: Int, userText: String, assistantText: String?, replyToMessageID: String?, account: String?
    ) {
        if let index = messages.firstIndex(where: { $0.id == userMessageID }) {
            messages[index].didCompleteUserTurn = true
            runtime.saveChatMessages(messages, for: companion, expectedAccount: .some(account))
        }
        let turn = ProactiveCompletedTurn(id: id, userText: userText, assistantText: assistantText, replyToMessageID: replyToMessageID)
        onSuccessfulUserMessage(account, turn)
    }

    /// The model asked to attach a photo ([photo: …] tag in the raw
    /// stream — display surfaces never show it). Generate and append.
    private func deliverRequestedPhoto(from rawReply: String, requestedBy userText: String, account: String? = nil) async -> Bool {
        let account = account ?? AccountLocalCache.accountID
        let intentOK = PhotoRequestIntent.isExplicitRequest(userText)
        let (_, taggedDescription) = PhotoTag.extract(from: rawReply)
        guard intentOK else { return false }
        // Owner 2026-12-21: an explicit photo request must generate even
        // when the model forgets the [photo: ...] tag. The fallback scene
        // is deliberately generic; backend sanitisation keeps it
        // suggestive, never explicit.
        let description = taggedDescription ?? "candid photo of her in a natural everyday moment, looking at the camera with a teasing smile, vertical framing"

        // Shimmer placeholder appears instantly (owner 2026-07-17: the
        // user must SEE that a photo is coming), then becomes the photo.
        let placeholderId = FigmaChatMessage.nextId()
        messages.append(FigmaChatMessage(
            id: placeholderId, fromUser: false,
            kind: .generatingPhoto(landscape: PhotoTag.isLandscape(description)),
            time: FigmaChatMessage.currentTimeString()
        ))

        let url = await runtime.generateChatPhoto(for: companion, description: description, expectedAccount: .some(account))
        guard AccountLocalCache.isStillCurrent(account),
              let index = messages.firstIndex(where: { $0.id == placeholderId }) else { return false }
        if let url {
            messages[index] = FigmaChatMessage(
                id: placeholderId, fromUser: false,
                kind: .photo(unlocked: true, caption: "", imageUrl: url),
                time: FigmaChatMessage.currentTimeString(),
                photoAspect: PhotoTag.isLandscape(description) ? 16.0 / 9.0 : 9.0 / 16.0
            )
        } else {
            // Never vanish silently (owner 2026-07-18: a placeholder that
            // appears then disappears with no explanation reads as a bug).
            messages[index] = FigmaChatMessage(
                id: placeholderId, fromUser: false,
                kind: .text(String(localized: "ugh, the photo wouldn't send… I'll show you later 😔", comment: "In-character line when photo generation fails")),
                time: FigmaChatMessage.currentTimeString()
            )
        }
        runtime.saveChatMessages(messages, for: companion, expectedAccount: .some(account))
        return url != nil
    }

    private func streamAssistantReply(previousMessages: [FigmaChatMessage], userText: String) {
        guard !userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !runtime.isStreaming else { return }
        let account = AccountLocalCache.accountID
        let assistantId = FigmaChatMessage.nextId()
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(""), time: FigmaChatMessage.currentTimeString()))
        runtime.saveChatMessages(messages, for: companion)
        replyTask = Task {
            var rawReply = ""
            let delivered = await runtime.streamReply(companion: companion, messages: previousMessages, userText: userText) { delta in
                rawReply += delta
                appendAssistantDelta(delta, to: assistantId, account: account)
            }
            guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
            if delivered, let index = messages.firstIndex(where: { $0.id == assistantId }),
               !messages[index].textContent.isEmpty {
                messages[index].syncIncomplete = false
                runtime.saveChatMessages(messages, for: companion, expectedAccount: .some(account))
            }
            _ = await deliverRequestedPhoto(from: rawReply, requestedBy: userText, account: account)
            // Also cover the case where the request reported success but the
            // reply text came back empty (e.g. provider returned an empty
            // completion) — without this, the placeholder bubble is left
            // showing "..." forever since only the failure path replaced it.
            if let index = messages.firstIndex(where: { $0.id == assistantId }), messages[index].textContent.isEmpty {
                messages[index] = FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(runtime.statusMessage ?? "I couldn't reply just now."), time: FigmaChatMessage.currentTimeString(), syncIncomplete: true)
                runtime.saveChatMessages(messages, for: companion, expectedAccount: .some(account))
            }
            replyTask = nil
        }
    }

    private func appendAssistantDelta(_ delta: String, to id: Int, account: String?) {
        guard AccountLocalCache.isStillCurrent(account),
              let index = messages.firstIndex(where: { $0.id == id }) else { return }
        let combined = EmotionTags.strip(messages[index].textContent + delta)
        messages[index] = FigmaChatMessage(id: id, fromUser: false, kind: .text(combined), time: messages[index].time,
                                           syncID: messages[index].syncID, syncIncomplete: true)
        runtime.saveChatMessages(messages, for: companion, expectedAccount: .some(account))
    }
}

private struct ComposerTextField: View {
    let name: String
    @Binding var text: String

    var body: some View {
        TextField("Message \(name)...", text: $text,
                  prompt: Text("Type...").foregroundStyle(.white.opacity(0.72)), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.body)
            .foregroundStyle(.white)
            .tint(.white)
            .lineLimit(1...5)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
    }
}

private struct ComposerSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.leading, 16)
            .padding(.trailing, 3)
            .modifier(VeloraControlGlass(cornerRadius: 22))
    }
}

private struct ComposerSendIcon: View {
    var symbol = "arrow.up"
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.black)
            .frame(width: 36, height: 36)
            .background(.white, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Circle())
    }
}

private struct LiveTextComposer: View {
    let name: String
    @Binding var text: String
    let send: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canSend: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ComposerTextField(name: name, text: $text)
                .onSubmit { if canSend { send() } }
            if canSend {
                Button(action: send) { ComposerSendIcon() }
                    .buttonStyle(VeloraPressButtonStyle())
                    .accessibilityLabel("Send")
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .modifier(ComposerSurface())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: canSend)
    }
}

// Non-generic on purpose: the generic shape version made the type
// checker fail to produce a diagnostic at the composer call site
// (simulator build 2026-12-21). Corner radius covers both the capsule
// field and the circular attach button.
struct VeloraControlGlass: ViewModifier {
    let cornerRadius: CGFloat
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.thinMaterial, in: shape)
        }
    }
}

struct FigmaChatMessage: Identifiable, Codable, Sendable {
    let id: Int
    let fromUser: Bool
    var kind: Kind
    let time: String
    /// Width/height ratio of a `.photo` bubble, stored at creation time so
    /// history re-entry can reserve the bubble's final frame before the
    /// image data loads — the whole thread lays out at its true height on
    /// the first frame. Optional: legacy messages saved without it decode
    /// as nil and fall back to the flexible sizing.
    var photoAspect: Double? = nil
    var isProactiveInboxMessage: Bool? = nil
    var proactiveMessageID: String? = nil
    var didCompleteUserTurn: Bool? = nil
    // Retain the original Codable keys for all three story threads.
    var isVivienneStoryEcho: Bool? = nil
    var vivienneStoryEvent: String? = nil
    // A spoken closing line remains ordinary assistant context for the user's reply.
    var spaceClosingID: String? = nil
    // A local display id may be renumbered when two histories merge.
    var contextDate: Date? = .now
    var syncID: String? = UUID().uuidString
    var restoredFromServer: Bool? = nil
    var syncIncomplete: Bool? = nil

    func uploadID(account: String, companion: String) -> String {
        syncID ?? "\(account)-\(companion)-\(id)"
    }

    var textContent: String {
        switch kind {
        case .text(let text):
            return text
        case .photo(_, let caption, _):
            return caption
        case .voice(let duration):
            return "Voice message \(duration)"
        case .userImage(_, let caption):
            return caption.isEmpty ? "User shared an image." : caption
        case .generatingPhoto:
            return ""
        }
    }

    var chatDTO: ChatMessageDTO? {
        guard isVivienneStoryEcho != true, vivienneStoryEvent == nil else { return nil }
        let text = textContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return ChatMessageDTO(role: fromUser ? .user : .assistant, content: text)
    }

    enum Kind: Codable, Sendable {
        case text(String)
        case photo(unlocked: Bool, caption: String, imageUrl: String? = nil)
        /// Transient shimmer bubble while a requested photo generates —
        /// replaced by .photo on success, dropped on failure/reload.
        case generatingPhoto(landscape: Bool)
        case voice(duration: String)
        case userImage(data: Data, caption: String)
    }

    static func seed(for companion: CompanionProfile) -> [FigmaChatMessage] {
        [
            FigmaChatMessage(id: 1, fromUser: false, kind: .text(companion.chatGreeting), time: currentTimeString())
        ]
    }

    var previewText: String {
        switch kind {
        case .text(let t): return t
        case .photo: return "📷 Photo"
        case .voice: return "🎤 Voice message"
        case .userImage: return "📷 Photo"
        case .generatingPhoto: return "📷 Photo"
        }
    }

    static func nextId() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    static func currentTimeString(date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "h:mm a"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: date)
    }
}

private struct VeloraChatBubbleSurface: View {
    let fromUser: Bool
    /// Conversation-only dark variant (2026-12-11 #10): black
    /// semi-transparent fill matching the owner's Ruby reference
    /// shot — photo faintly shows through, white text stays
    /// readable. Defaults to false so Live keeps its approved
    /// white 0.10 surface.
    var dark: Bool = false
    static let userText = Color(hex: 0x33101F)

    var body: some View {
        let shape = FigmaChatBubbleShape(fromUser: fromUser)
        if fromUser {
            // Own bubble: rose-gold gloss gradient + top highlight +
            // rose glow (Midnight Rose CTA treatment, dark text).
            // The gloss is an overlay on the gradient INSIDE the
            // background so it stays visible above the opaque
            // gradient and below the text.
            shape
                .fill(VeloraRedesign.ctaGradient)
                .shadow(color: VeloraRedesign.shadowRose.opacity(0.35), radius: 14, x: 0, y: 6)
        } else if dark {
            // Conversation companion bubble (fix 2026-12-11 #10):
            // black semi-transparent fill per the owner's Ruby
            // reference shot — dark enough for white text, sheer
            // enough for the photo to show through. No gloss, no
            // border, no violet shadow. Live keeps the white 0.10
            // surface (dark defaults to false there).
            shape
                .fill(Color.black.opacity(0.60))
        } else {
            // Companion bubble (fix 2026-12-11 #8): identical to the
            // Live bubble surface — flat white 0.10 fill, no gloss, no
            // border, no violet shadow. The old gradient + top gloss +
            // white border + violet halo read purple over the ambient
            // background; Live's flat fill over its dimmed shade reads
            // clean, so the conversation bubble now uses the same
            // surface. Own rose bubble untouched.
            shape
                .fill(Color.white.opacity(0.10))
        }
    }
}

private struct FigmaChatBubbleShape: Shape {
    let fromUser: Bool

    func path(in rect: CGRect) -> Path {
        let radii = RectangleCornerRadii(
            topLeading: 16,
            bottomLeading: fromUser ? 16 : 6,
            bottomTrailing: fromUser ? 6 : 16,
            topTrailing: 16
        )
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}

private struct LiveRoomScreen: View {
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    let onNavigate: (VeloraScreen) -> Void
    let onBack: () -> Void
    @State private var selectedMood: LiveMood?
    @State private var activePanel: LivePanel = .mood
    @State private var liveInput = ""
    @State private var elapsed = 0
    @State private var sentGift: LiveGift?
    @State private var floatingMood: LiveMood?
    @State private var messages: [LiveMessage] = [
        LiveMessage(fromUser: false, text: "Hey, you made it! I was hoping you'd show up tonight", emoji: "🌙"),
        LiveMessage(fromUser: true, text: "Wouldn't miss it."),
        LiveMessage(fromUser: false, text: "Tell me something — what's been on your mind today?")
    ]

    private let moods: [LiveMood] = [
        LiveMood(id: "love", label: "Love", emoji: "💞"),
        LiveMood(id: "smile", label: "Smile", emoji: "😊"),
        LiveMood(id: "fire", label: "Fire", emoji: "🔥"),
        LiveMood(id: "soft", label: "Soft", emoji: "😢"),
        LiveMood(id: "spark", label: "Spark", emoji: "✨"),
        LiveMood(id: "night", label: "Night", emoji: "🌙")
    ]
    private let gifts: [LiveGift] = [
        LiveGift(icon: "🍫", name: "Choco", cost: 5),
        LiveGift(icon: "🌹", name: "Rose", cost: 10),
        LiveGift(icon: "⭐", name: "Star", cost: 25),
        LiveGift(icon: "🎵", name: "Song", cost: 30),
        LiveGift(icon: "💎", name: "Diamond", cost: 100),
        LiveGift(icon: "🏆", name: "Trophy", cost: 200)
    ]
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                CompanionImage(companion: companion)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()

                VStack(spacing: 0) {
                    liveTopBar
                    Spacer()
                    liveFeed
                    bottomPanel
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .onAppear {
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                Task { @MainActor in
                    elapsed += 1
                }
            }
        }
        .dismissKeyboardOnTap()
    }

    private var liveTopBar: some View {
        HStack {
            HStack(spacing: 10) {
                CompanionImage(companion: companion)
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(VeloraPalette.primary.opacity(0.70), lineWidth: 2))
                VStack(alignment: .leading, spacing: 2) {
                    Text(companion.callName)
                        .font(.system(size: 14, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                    HStack(spacing: 4) {
                        Image(systemName: "eye")
                            .font(.system(size: 10))
                        Text("247 watching")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(VeloraPalette.muted)
                }
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(VeloraPalette.primary).frame(width: 6, height: 6).shadow(color: VeloraPalette.primary, radius: 5)
                Text("LIVE")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.8)
                Text(formatElapsed)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.60))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(VeloraPalette.primary.opacity(0.22), in: Capsule())
            .overlay(Capsule().stroke(VeloraPalette.primary.opacity(0.55)))
            Spacer()
            Button("Leave", action: onBack)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.75))
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(Color.black.opacity(0.45), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18)))
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }

    private var liveFeed: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 8) {
                if let sentGift {
                    HStack(spacing: 8) {
                        EmojiText(sentGift.icon, size: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("You sent a \(sentGift.name)!")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                            HStack(spacing: 3) {
                                Text("\(companion.callName) loves it")
                                EmojiText("✨", size: 10)
                            }
                            .font(.system(size: 10))
                            .foregroundStyle(Color.white.opacity(0.50))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(VeloraPalette.primary.opacity(0.20), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(VeloraPalette.primary.opacity(0.45)))
                }

                VStack(spacing: 6) {
                    ForEach(messages) { message in
                        HStack {
                            if message.fromUser { Spacer() }
                            HStack(alignment: .lastTextBaseline, spacing: 4) {
                                Text(message.text)
                                    .font(.system(size: 13))
                                    .foregroundStyle(message.fromUser ? VeloraRedesign.ctaText : .white)
                                    .lineSpacing(2)
                                if let emoji = message.emoji {
                                    EmojiText(emoji, size: 13)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: 240, alignment: .leading)
                            .background(
                                message.fromUser ? AnyShapeStyle(VeloraPalette.primaryGradient) : AnyShapeStyle(Color.white.opacity(0.10)),
                                in: LiveBubbleShape(fromUser: message.fromUser)
                            )
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = message.text
                                } label: {
                                    Label("Copy", systemImage: "doc.on.doc")
                                }
                                if message.fromUser {
                                    Button {
                                        editLiveMessage(message)
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                }
                                Button(role: .destructive) {
                                    deleteLiveMessage(message)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            if !message.fromUser { Spacer() }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)

            if let floatingMood {
                EmojiText(floatingMood.emoji, size: 54)
                    .offset(y: -120)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private var bottomPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                ForEach(LivePanel.allCases) { panel in
                    Button {
                        activePanel = panel
                    } label: {
                        HStack(spacing: 6) {
                            EmojiText(panel.emoji, size: 14)
                                .opacity(activePanel == panel ? 1 : 0.50)
                            Text(panel.label)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(activePanel == panel ? .white : Color.white.opacity(0.40))
                        }
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(activePanel == panel ? VeloraPalette.primary : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
                if let selectedMood {
                    EmojiText(selectedMood.emoji, size: 16)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(VeloraPalette.primary.opacity(0.20), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(VeloraPalette.primary.opacity(0.35)))
                }
            }
            .padding(4)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

            if activePanel == .mood {
                HStack(spacing: 0) {
                    ForEach(moods) { mood in
                        Button { handleMood(mood) } label: {
                            EmojiText(mood.emoji, size: 22)
                                .frame(width: 44, height: 44)
                                .background(selectedMood == mood ? VeloraPalette.primary.opacity(0.35) : Color.white.opacity(0.08), in: Circle())
                                .overlay(Circle().stroke(selectedMood == mood ? VeloraPalette.primary : Color.white.opacity(0.10), lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                HStack(spacing: 8) {
                    ForEach(gifts) { gift in
                        Button { handleGift(gift) } label: {
                            VStack(spacing: 2) {
                                EmojiText(gift.icon, size: 22)
                                HStack(spacing: 2) {
                                    Image(systemName: "bolt.fill")
                                        .font(.system(size: 8))
                                        .foregroundStyle(VeloraPalette.cyan)
                                    Text("\(gift.cost)")
                                        .font(.system(size: 9))
                                        .foregroundStyle(VeloraPalette.muted)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 8) {
                IconCircle(systemImage: "sparkles", size: 36)
                LiveTextComposer(name: companion.callName, text: $liveInput, send: sendMessage)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(VeloraPalette.background.opacity(0.95), in: UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.09)).frame(height: 1)
        }
    }

    private var formatElapsed: String {
        let mins = elapsed / 60
        let secs = elapsed % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private func handleMood(_ mood: LiveMood) {
        selectedMood = selectedMood == mood ? nil : mood
        if selectedMood != nil {
            withAnimation(.easeOut(duration: 0.25)) { floatingMood = mood }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                withAnimation(.easeOut(duration: 0.25)) { floatingMood = nil }
            }
        }
    }

    private func handleGift(_ gift: LiveGift) {
        Task {
            // Insufficient Energy raises the out-of-Energy alert; do not
            // also yank the user to the paywall behind it.
            guard await runtime.consumeCoinsIfNeeded(cost: gift.cost) else { return }
            sentGift = gift
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                sentGift = nil
            }
        }
    }

    private func editLiveMessage(_ message: LiveMessage) {
        guard message.fromUser else { return }
        liveInput = message.text
        deleteLiveMessage(message)
    }

    private func deleteLiveMessage(_ message: LiveMessage) {
        messages.removeAll { $0.id == message.id }
    }

    private func sendMessage() {
        let text = liveInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !runtime.isStreaming else { return }
        let history = messages.map {
            FigmaChatMessage(
                id: FigmaChatMessage.nextId(),
                fromUser: $0.fromUser,
                kind: .text($0.text),
                time: FigmaChatMessage.currentTimeString()
            )
        }
        messages.append(LiveMessage(fromUser: true, text: text))
        liveInput = ""
        Task {
            var reply = ""
            _ = await runtime.streamReply(companion: companion, messages: history, userText: text) { delta in
                reply += delta
                if let last = messages.indices.last, !messages[last].fromUser {
                    messages[last] = LiveMessage(fromUser: false, text: reply, emoji: selectedMood?.emoji ?? "🌙")
                } else {
                    messages.append(LiveMessage(fromUser: false, text: reply, emoji: selectedMood?.emoji ?? "🌙"))
                }
            }
            if reply.isEmpty {
                messages.append(LiveMessage(fromUser: false, text: runtime.statusMessage ?? "I couldn't reply just now.", emoji: "🌙"))
            }
        }
    }
}

private enum LivePanel: CaseIterable, Identifiable {
    case mood
    case gift

    var id: String { label }
    var label: String {
        switch self {
        case .mood: return "Mood"
        case .gift: return "Gift"
        }
    }

    var emoji: String {
        switch self {
        case .mood: return "😊"
        case .gift: return "🎁"
        }
    }
}

private struct LiveMood: Identifiable, Equatable {
    let id: String
    let label: String
    let emoji: String
}

private struct LiveGift: Identifiable, Equatable {
    let icon: String
    let name: String
    let cost: Int
    var id: String { name }
}

private struct EmojiText: View {
    let value: String
    let size: CGFloat

    init(_ value: String, size: CGFloat) {
        self.value = value
        self.size = size
    }

    var body: some View {
        if let imageName {
            Image(imageName)
                .resizable()
                .scaledToFit()
                .frame(width: size + 4, height: size + 4)
        } else {
            Text(value)
                .font(.system(size: size))
                .frame(width: size + 4, height: size + 4)
        }
    }

    private var imageName: String? {
        switch value {
        case "💞": return "velora_emoji_love"
        case "😊": return "velora_emoji_smile"
        case "🔥": return "velora_emoji_fire"
        case "😢": return "velora_emoji_soft"
        case "✨": return "velora_emoji_spark"
        case "🌙": return "velora_emoji_night"
        case "🌹": return "velora_emoji_rose"
        case "💎": return "velora_emoji_diamond"
        case "⭐": return "velora_emoji_star"
        case "🍫": return "velora_emoji_chocolate"
        case "🎵": return "velora_emoji_song"
        case "🏆": return "velora_emoji_trophy"
        case "🎁": return "velora_emoji_gift"
        case "💫": return "velora_emoji_dizzy"
        case "😍": return "velora_emoji_heart_eyes"
        default: return nil
        }
    }
}

private struct LiveMessage: Identifiable {
    let id = UUID()
    let fromUser: Bool
    let text: String
    var emoji: String?
}

private struct LiveBubbleShape: Shape {
    let fromUser: Bool

    func path(in rect: CGRect) -> Path {
        let radii = RectangleCornerRadii(
            topLeading: 16,
            bottomLeading: fromUser ? 16 : 5,
            bottomTrailing: fromUser ? 5 : 16,
            topTrailing: 16
        )
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}

/// "Live" — a real-time video-call-style conversation: same voice pipeline as
/// `VoiceCallScreen`, but the companion is a live Live2D character instead of a
/// static photo, with mouth-sync driven by TTS playback amplitude and expression
/// driven by the emotion tags the LLM already emits (see `EmotionTags`).
/// "Live" — everything `VoiceCallScreen` does (auto-connect, auto-greeting, always-on
/// mic that pauses only for her own voice, barge-in), plus a live Live2D character
/// with mouth-sync + emotion-driven expression, a text-input fallback, and gifting.
private struct Live2DRoomScreen: View {
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    let onBack: () -> Void
    /// Lets the out-of-Energy notice open the store without the router
    /// yanking the user out of a live call on its own.
    let onNavigate: (VeloraScreen) -> Void
    let tabBar: VeloraTabBar

    @State private var showOutOfEnergy = false
    @State private var speechRecognizer = SpeechRecognizer()
    @State private var messages: [FigmaChatMessage] = []
    @State private var callActive = false
    @State private var currentMouthOpen: Float = 0
    @State private var currentExpression = "calm"
    @State private var amplitudeTask: Task<Void, Never>?
    @State private var turnTask: Task<Void, Never>?
    @State private var isTextInputMode = false
    @State private var inputText = ""
    // Gift tray is visible by default (owner decision 2026-07-16); the
    // gift button in the header collapses/expands it.
    @State private var showGifts = true
    @State private var showMicExplanation = false
    @State private var sentGift: LiveGift?
    @FocusState private var inputFocused: Bool

    private let gifts: [LiveGift] = [
        LiveGift(icon: "🍫", name: "Choco", cost: 5),
        LiveGift(icon: "🌹", name: "Rose", cost: 10),
        LiveGift(icon: "⭐", name: "Star", cost: 25),
        LiveGift(icon: "🎵", name: "Song", cost: 30),
        LiveGift(icon: "💎", name: "Diamond", cost: 100),
        LiveGift(icon: "🏆", name: "Trophy", cost: 200)
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            Live2DCharacterView(
                modelName: companion.live2DModelName,
                modelSubdirectory: companion.live2DModelSubdirectory,
                mouthOpenValue: currentMouthOpen,
                expression: currentExpression,
                // No entrance motion: the 14-second login animation left the
                // first-ever visit sitting on a black screen and the cause was
                // never pinned down, so the character is shown straight away
                // instead (owner decision 2026-07-25).
                initialMotion: "none",
                onInitialMotionPlayed: {}
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()

            // Draft `.live-existing .shade` (fix 2026-12-10 #7): top
            // scrim for the top bar, clear middle, deep bottom scrim
            // for the composer/tray — verbatim draft gradient.
            LinearGradient(
                stops: [
                    .init(color: Color(hex: 0x0A0410).opacity(0.50), location: 0.0),
                    .init(color: .clear, location: 0.26),
                    .init(color: .clear, location: 0.52),
                    .init(color: Color(hex: 0x0A0410).opacity(0.92), location: 0.96)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                liveTopBar
                if speechRecognizer.isListening {
                    // Unmistakable recording state, same as chat voice input.
                    HStack(spacing: 7) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 9, height: 9)
                        Text(String(localized: "Listening…"))
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(VeloraRedesign.text)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .veloraGlass(in: Capsule())
                    .padding(.top, 8)
                    .accessibilityLabel(Text(String(localized: "Listening…")))
                }
                Spacer()
                if let sentGift {
                    giftToast(sentGift)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }
                if let last = messages.last {
                    voiceMessageRow(last)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
                if showOutOfEnergy {
                    OutOfEnergyNotice { onNavigate(.creditsStore) }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
                if showGifts {
                    giftTray
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
                composer
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !inputFocused {
                tabBar
                    .padding(.top, 8)
            }
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        // Tapping away closes the keyboard here like it does everywhere else
        // in the app — the Live composer was the one text field that never got
        // this (owner report 2026-07-28).
        .dismissKeyboardOnTap()
        .task(id: companion.id) {
            messages = runtime.loadChatMessages(for: companion).filter {
                if case .generatingPhoto = $0.kind { return false }
                return true
            }
            // First call: explain the microphone before any system
            // permission prompt, same one-time flag as chat voice input
            // (batch 3 self-check). Cancel leaves the call unstarted.
            if UserDefaults.standard.bool(forKey: "velora.micUseExplained") {
                await beginCall()
            } else {
                showMicExplanation = true
            }
        }
        .onChange(of: runtime.topUpPromptCount) { _, _ in
            withAnimation(.easeOut(duration: 0.25)) { showOutOfEnergy = true }
        }
        .onDisappear {
            endCall()
        }
        .alert(String(localized: "Use your microphone?"), isPresented: $showMicExplanation) {
            Button(String(localized: "Continue")) {
                UserDefaults.standard.set(true, forKey: "velora.micUseExplained")
                Task { await beginCall() }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "Velora listens through your microphone during the call so she can hear you. Listening stops when you end the call or mute."))
        }
    }

    private var liveTopBar: some View {
        HStack(spacing: 12) {
            VeloraBackButton(action: onBack)
            // No photo avatar here on purpose: the Live room is a pure
            // Live2D/anime experience — mixing a photoreal portrait into it
            // reads as two different products (owner call, 2026-07-16).
            VStack(alignment: .leading, spacing: 2) {
                Text(companion.callName)
                    .font(.system(size: 15, weight: .bold, design: .serif))
                    .foregroundStyle(VeloraRedesign.text)
                Text(callActive ? "Live" : "Connecting...")
                    .font(.system(size: 11))
                    .foregroundStyle(callActive ? VeloraRedesign.rose : VeloraRedesign.textMuted)
            }
            Spacer()
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showGifts.toggle() }
            } label: {
                VeloraHeaderIcon(symbol: "gift.fill", tint: showGifts ? VeloraRedesign.rose : VeloraRedesign.text)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Gifts")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private func voiceMessageRow(_ message: FigmaChatMessage) -> some View {
        HStack {
            if message.fromUser { Spacer() }
            Text(message.textContent)
                .font(VeloraRedesign.sans(14.5, message.fromUser ? .semibold : .regular))
                .lineSpacing(4)
                .foregroundStyle(message.fromUser ? VeloraChatBubbleSurface.userText : VeloraRedesign.text)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(VeloraChatBubbleSurface(fromUser: message.fromUser))
                .frame(maxWidth: 260, alignment: message.fromUser ? .trailing : .leading)
            if !message.fromUser { Spacer() }
        }
    }

    private func giftToast(_ gift: LiveGift) -> some View {
        HStack(spacing: 8) {
            EmojiText(gift.icon, size: 20)
            Text("You sent a \(gift.name)! \(companion.callName) loves it ✨")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(VeloraRedesign.text)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        // Deep translucent panel (fix 2026-12-10 #7): draft live glass
        // rgba(24,10,34,.52) instead of milky ultraThinMaterial.
        .veloraPanel(in: RoundedRectangle(cornerRadius: 16, style: .continuous), top: Color(hex: 0x180A22).opacity(0.52), bottom: Color(hex: 0x180A22).opacity(0.52))
        .shadow(color: VeloraRedesign.shadowViolet.opacity(0.30), radius: 12, x: 0, y: 4)
    }

    private var giftTray: some View {
        HStack(spacing: 8) {
            ForEach(gifts) { gift in
                Button { sendGift(gift) } label: {
                    VStack(spacing: 2) {
                        EmojiText(gift.icon, size: 20)
                        HStack(spacing: 2) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 8))
                                .foregroundStyle(VeloraPalette.cyan)
                            Text("\(gift.cost)")
                                .font(.system(size: 9))
                                .foregroundStyle(VeloraRedesign.textMuted)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    // Deep translucent panel (fix 2026-12-10 #7): draft
                    // live glass rgba(24,10,34,.52), not milky glass.
                    .veloraPanel(in: RoundedRectangle(cornerRadius: 12, style: .continuous), top: Color(hex: 0x180A22).opacity(0.52), bottom: Color(hex: 0x180A22).opacity(0.52))
                    .shadow(color: VeloraRedesign.shadowViolet.opacity(0.30), radius: 12, x: 0, y: 4)
                }
                .buttonStyle(VeloraPressButtonStyle())
            }
        }
    }

    /// Tap the transcript to switch to typing (mic pauses); send or tap the mic
    /// icon to switch back (mic resumes) — voice and text are never both live.
    /// Match the chat field height and keep the separate call control.
    private var composer: some View {
        HStack(spacing: 8) {
            if isTextInputMode {
                LiveTextComposer(name: companion.callName, text: $inputText, send: sendTyped)
                    .focused($inputFocused)
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(speechRecognizer.isListening ? Color.red
                              : callActive ? VeloraRedesign.rose : VeloraRedesign.textMuted)
                        .frame(width: 7, height: 7)
                    // Nothing recognised while she speaks is shown: the echo
                    // filter only rules on a finished utterance, so leaked
                    // fragments of her own line surfaced here first and were
                    // wiped a second later — it read as "my words got sent and
                    // then vanished" (owner report 2026-07-27). The Call screen
                    // already suppressed this; the Live composer did not.
                    Text(speechRecognizer.isTTSPlaying || speechRecognizer.transcript.isEmpty
                         ? String(localized: "Listening…")
                         : speechRecognizer.transcript)
                        .font(.system(size: 13))
                        .foregroundStyle(VeloraRedesign.text)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .modifier(VeloraControlGlass(cornerRadius: 22))
                .contentShape(Rectangle())
                .onTapGesture {
                    isTextInputMode = true
                    speechRecognizer.pauseListening()
                    inputFocused = true
                }
            }

            Button(action: endAndBack) {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(VeloraPalette.destructive, in: Circle())
                    .overlay(Circle().stroke(VeloraRedesign.glassRim, lineWidth: 1))
                    .shadow(color: VeloraRedesign.shadowViolet.opacity(0.45), radius: 10, x: 0, y: 4)
            }
            .buttonStyle(VeloraPressButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, inputFocused ? 8 : 18)
        // No band background (owner 2026-12-12, same fix as chat): only
        // the input panel itself is dark translucent.
    }

    private func sendGift(_ gift: LiveGift) {
        Task {
            guard await runtime.consumeCoinsIfNeeded(cost: gift.cost) else { return }
            withAnimation { sentGift = gift }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
                sentGift = nil
            }
            // The paid moment: she must acknowledge the gift immediately, in
            // character — cut off whatever she was saying and react.
            turnTask?.cancel()
            amplitudeTask?.cancel()
            currentMouthOpen = 0
            runtime.stopSpeaking()
            speechRecognizer.stopBargeInMonitor()
            speechRecognizer.isTTSPlaying = false
            turnTask = Task { await speakGiftReaction(gift) }
        }
    }

    @MainActor
    private func speakGiftReaction(_ gift: LiveGift) async {
        let account = AccountLocalCache.accountID
        speechRecognizer.pauseListening()
        let assistantId = max(FigmaChatMessage.nextId(), (messages.last?.id ?? 0) + 1)
        let priorMessages = messages.filter { $0.syncIncomplete != true }
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(""),
                                         time: FigmaChatMessage.currentTimeString(), syncIncomplete: true))

        var reply = ""
        let ok = await runtime.streamGiftReaction(
            companion: companion,
            messages: priorMessages,
            giftName: gift.name,
            giftCost: gift.cost
        ) { delta in
            reply += delta
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account)
        }
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
        if ok, !reply.isEmpty {
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account, completed: true)
            await speakAloud(reply)
        } else {
            messages.removeAll { $0.id == assistantId }
        }
        if callActive, !isTextInputMode { speechRecognizer.resumeListening() }
    }

    private func sendTyped() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        inputText = ""
        isTextInputMode = false
        turnTask = Task { await handleUtterance(text) }
    }

    private func beginCall() async {
        let allowed = await speechRecognizer.requestPermissions()
        guard allowed else { return }
        // Stale global status (e.g. "Restore failed" from Settings) must
        // not leak into the call UI (owner bug 2026-07-17).
        runtime.statusMessage = nil
        CallAudioSession.begin()
        speechRecognizer.continuousMode = true
        speechRecognizer.onUtteranceComplete = { text in
            turnTask = Task { await handleUtterance(text) }
        }
        speechRecognizer.onBargeIn = { handleBargeIn() }
        speechRecognizer.setListeningEnabled(true)
        // Start the engine NOW so the one-time voice-processing volume dip
        // happens at connect, not during her first line.
        speechRecognizer.startListening()
        callActive = true
        turnTask = Task { await speakOpening() }
    }

    private func endCall() {
        turnTask?.cancel()
        amplitudeTask?.cancel()
        runtime.stopSpeaking()
        speechRecognizer.continuousMode = false
        speechRecognizer.setListeningEnabled(false)
        speechRecognizer.stopListening()
        speechRecognizer.stopBargeInMonitor()
        currentMouthOpen = 0
        callActive = false
        CallAudioSession.end()
    }

    private func endAndBack() {
        endCall()
        onBack()
    }

    private func handleBargeIn() {
        turnTask?.cancel()
        amplitudeTask?.cancel()
        currentMouthOpen = 0
        runtime.stopSpeaking()
        speechRecognizer.stopBargeInMonitor()
        speechRecognizer.isTTSPlaying = false
        withAnimation(.easeInOut(duration: 0.2)) { currentExpression = "surprised" }
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if callActive, !isTextInputMode { speechRecognizer.resumeListening() }
        }
    }

    @MainActor
    private func speakOpening() async {
        let account = AccountLocalCache.accountID
        let assistantId = max(FigmaChatMessage.nextId(), (messages.last?.id ?? 0) + 1)
        let priorMessages = messages.filter { $0.syncIncomplete != true }
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(""),
                                         time: FigmaChatMessage.currentTimeString(), syncIncomplete: true))

        var reply = ""
        let ok = await runtime.streamOpening(companion: companion, messages: priorMessages) { delta in
            reply += delta
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account)
        }
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
        if ok, !reply.isEmpty {
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account, completed: true)
            await speakAloud(reply, userInitiated: false)
        } else {
            messages.removeAll { $0.id == assistantId }
        }
        if callActive, !isTextInputMode { speechRecognizer.resumeListening() }
    }

    @MainActor
    private func handleUtterance(_ text: String) async {
        guard !runtime.isStreaming else { return }
        let account = AccountLocalCache.accountID
        // No pauseListening here — the mic stays open through the whole turn
        // (thinking + speaking); AEC handles the echo.

        let previousMessages = messages.filter { $0.syncIncomplete != true }
        let userId = max(FigmaChatMessage.nextId(), (messages.last?.id ?? 0) + 1)
        let assistantId = userId + 1
        messages.append(FigmaChatMessage(id: userId, fromUser: true, kind: .text(text), time: FigmaChatMessage.currentTimeString()))
        runtime.saveChatMessages(messages.filter { $0.syncIncomplete != true }, for: companion, expectedAccount: .some(account))
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(""),
                                         time: FigmaChatMessage.currentTimeString(), syncIncomplete: true))

        var reply = ""
        let delivered = await runtime.streamReply(
            companion: companion, messages: previousMessages, userText: text, requireDone: true
        ) { delta in
            reply += delta
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account)
        }
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
        let completed = delivered && !reply.isEmpty
        if reply.isEmpty { reply = runtime.statusMessage ?? "I couldn't reply just now." }
        runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                companion: companion, account: account, completed: completed)
        await speakAloud(reply)
        if callActive, !isTextInputMode {
            speechRecognizer.resumeListening()
        }
    }

    /// Plays `rawReply` (still carrying emotion tags) aloud: switches the Live2D
    /// expression, mouth-syncs to the live TTS amplitude, and keeps barge-in armed.
    @MainActor
    private func speakAloud(_ rawReply: String, userInitiated: Bool = true) async {
        // Photo request in a call: generate in the background — it lands
        // in the chat thread, and she can mention it naturally.
        if let photoDescription = PhotoTag.extract(from: rawReply).description {
            Task { await runtime.generateChatPhotoDetached(for: companion, description: photoDescription) }
        }
        let (spokenText, emotion) = EmotionTags.extractLast(from: rawReply)
        withAnimation(.easeInOut(duration: 0.3)) {
            currentExpression = emotion ?? "calm"
        }

        // Nothing left to say once tags are stripped (e.g. the reply was just a
        // bare "[happy]") — skip TTS entirely rather than sending empty text.
        guard !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        // Mic stays OPEN during playback (owner decision 2026-07-17): the
        // voiceChat session's AEC subtracts her voice from the mic feed, and
        // the recognizer's echo-text filter drops any leakage. No more
        // pause → 700ms tail → engine restart, so the user can speak the
        // moment she finishes (or interrupt mid-sentence).
        speechRecognizer.currentSpokenText = spokenText
        speechRecognizer.isTTSPlaying = true
        amplitudeTask?.cancel()
        amplitudeTask = Task { @MainActor in
            var audioStarted = false
            while !Task.isCancelled {
                let amplitude = runtime.ttsAmplitude
                // First non-zero sample = her voice is actually out of the
                // speaker. Starts the barge-in protection window; isTTSPlaying
                // is set before synthesis and would open the window seconds
                // too early to protect anything.
                if !audioStarted, amplitude > 0 {
                    audioStarted = true
                    speechRecognizer.noteTTSAudioStarted()
                }
                currentMouthOpen = amplitude
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await runtime.speak(spokenText, companion: companion, userInitiated: userInitiated)
        amplitudeTask?.cancel()
        currentMouthOpen = 0
        speechRecognizer.isTTSPlaying = false
        // currentSpokenText is intentionally KEPT: echo often gets
        // transcribed during playback but silence-fires seconds later —
        // the recognizer clears it once real user speech is accepted.
    }
}

/// "Call" — pure voice, no visual, no text input: opens already connected (no
/// "Start" button), the companion speaks first, then the mic just stays open the
/// whole time, only pausing itself while she's talking so it doesn't hear itself.
/// Same live pipeline as `Live2DRoomScreen` below, minus the Live2D/text/gifts.
private struct VoiceCallScreen: View {
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    let onBack: () -> Void
    /// Lets the out-of-Energy notice open the store without the router
    /// yanking the user out of a live call on its own.
    let onNavigate: (VeloraScreen) -> Void

    @State private var showOutOfEnergy = false
    @State private var speechRecognizer = SpeechRecognizer()
    @State private var messages: [FigmaChatMessage] = []
    @State private var callActive = false
    @State private var turnTask: Task<Void, Never>?
    @State private var isMuted = false
    /// Launch config is `.defaultToSpeaker`, so calls start on speaker.
    @State private var isSpeakerOn = true
    @State private var callStart: Date?
    @State private var showMicExplanation = false

    // Minimal dark call screen (owner-approved 2026-07-16): name + timer up
    // top, a rounded square portrait under them, waveform + one live caption
    // line in the middle, and the standard mute / hang-up / speaker bar.
    var body: some View {
        VStack(spacing: 0) {
            topBar
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Text(companion.callName)
                        .font(.system(size: 28, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                    if let callStart, callActive {
                        Text(callStart, style: .timer)
                            .font(.system(size: 14, weight: .medium).monospacedDigit())
                            .foregroundStyle(VeloraPalette.muted)
                    } else {
                        Text("Connecting...")
                            .font(.system(size: 14))
                            .foregroundStyle(VeloraPalette.muted)
                    }
                    if speechRecognizer.isListening {
                        // Unmistakable recording state, same as chat voice input.
                        HStack(spacing: 7) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 9, height: 9)
                            Text(String(localized: "Listening…"))
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .accessibilityLabel(Text(String(localized: "Listening…")))
                    }
                }
                CompanionImage(companion: companion)
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )
            }
            .padding(.top, 12)
            Spacer()
            if showOutOfEnergy {
                OutOfEnergyNotice { onNavigate(.creditsStore) }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
            CallWaveform(runtime: runtime)
                .padding(.bottom, 22)
            captionLine
                .padding(.horizontal, 32)
            if let error = speechRecognizer.errorMessage ?? runtime.statusMessage {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
            }
            Spacer()
            controlBar
        }
        .frame(maxWidth: .infinity)
        .background(VeloraPalette.background.ignoresSafeArea())
        .swipeBack(action: endAndBack)
        .task(id: companion.id) {
            messages = runtime.loadChatMessages(for: companion).filter {
                if case .generatingPhoto = $0.kind { return false }
                return true
            }
            // First call: explain the microphone before any system
            // permission prompt, same one-time flag as chat voice input
            // (batch 3 self-check). Cancel leaves the call unstarted.
            if UserDefaults.standard.bool(forKey: "velora.micUseExplained") {
                await beginCall()
            } else {
                showMicExplanation = true
            }
        }
        .onChange(of: runtime.topUpPromptCount) { _, _ in
            withAnimation(.easeOut(duration: 0.25)) { showOutOfEnergy = true }
        }
        .onDisappear {
            endCall()
        }
        .alert(String(localized: "Use your microphone?"), isPresented: $showMicExplanation) {
            Button(String(localized: "Continue")) {
                UserDefaults.standard.set(true, forKey: "velora.micUseExplained")
                Task { await beginCall() }
            }
            Button(String(localized: "Cancel"), role: .cancel) { endAndBack() }
        } message: {
            Text(String(localized: "Velora listens through your microphone during the call so she can hear you. Listening stops when you end the call or mute."))
        }
    }

    private var topBar: some View {
        HStack {
            VeloraBackButton(action: endAndBack)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    /// Single live caption: the user's in-flight transcript while they speak,
    /// otherwise the tail of the latest message (head-truncated, like the
    /// reference design's "...so tell me about the dream." line).
    private var captionLine: some View {
        Group {
            if !speechRecognizer.transcript.isEmpty, !speechRecognizer.isTTSPlaying {
                Text(speechRecognizer.transcript)
            } else if let last = messages.last {
                Text("\u{201C}\(last.textContent)\u{201D}")
            } else {
                Text(" ")
            }
        }
        .font(.system(size: 15, weight: .regular).italic())
        .foregroundStyle(.white.opacity(0.70))
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .truncationMode(.head)
        .frame(minHeight: 40, alignment: .top)
        .animation(.easeInOut(duration: 0.2), value: speechRecognizer.transcript)
    }

    private var muteLabel: LocalizedStringKey {
        isMuted ? "Unmute" : "Mute"
    }

    private var controlBar: some View {
        HStack(spacing: 36) {
            Button(action: toggleMute) {
                Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isMuted ? Color.black : .white)
                    .frame(width: 56, height: 56)
                    .legacyButtonDecoration { $0.background(isMuted ? Color.white : Color.black.opacity(0.45), in: Circle()) }
            }
            .nativeGlassButton(circular: true, tint: isMuted ? .white.opacity(0.85) : .black.opacity(0.25), legacy: PlainButtonStyle())
            .accessibilityLabel(muteLabel)
            Button(action: endAndBack) {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .legacyButtonDecoration { label in
                        label.frame(width: 72, height: 72)
                            .background(Color(red: 0.93, green: 0.29, blue: 0.32), in: Circle())
                    }
            }
            .nativeProminentGlassButton(
                tint: Color(red: 0.93, green: 0.29, blue: 0.32),
                circular: true,
                legacy: PlainButtonStyle()
            )
            .accessibilityLabel(Text("End call"))
            Button(action: toggleSpeaker) {
                Image(systemName: isSpeakerOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSpeakerOn ? Color.black : .white)
                    .frame(width: 56, height: 56)
                    .legacyButtonDecoration { $0.background(isSpeakerOn ? Color.white : Color.black.opacity(0.45), in: Circle()) }
            }
            .nativeGlassButton(circular: true, tint: isSpeakerOn ? .white.opacity(0.85) : .black.opacity(0.25), legacy: PlainButtonStyle())
            .accessibilityLabel(Text("Speaker"))
            .accessibilityAddTraits(isSpeakerOn ? .isSelected : [])
        }
        .padding(.bottom, 26)
    }

    private func toggleMute() {
        isMuted.toggle()
        if isMuted {
            speechRecognizer.setListeningEnabled(false)
            speechRecognizer.pauseListening()
        } else {
            speechRecognizer.setListeningEnabled(true)
            if !speechRecognizer.isTTSPlaying { speechRecognizer.resumeListening() }
        }
    }

    /// Speaker ⇄ earpiece. The launch category carries `.defaultToSpeaker`,
    /// so routing to the earpiece requires re-setting the category without
    /// that option — a plain port override alone would snap back to speaker.
    private func toggleSpeaker() {
        isSpeakerOn.toggle()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                // Speaker on = speaker-forward videoChat for real loudness;
                // held to the ear, voiceChat's quieter handset curve is right.
                mode: isSpeakerOn ? .videoChat : .voiceChat,
                options: isSpeakerOn ? [.defaultToSpeaker, .allowBluetoothHFP] : [.allowBluetoothHFP]
            )
            try session.overrideOutputAudioPort(isSpeakerOn ? .speaker : .none)
        } catch {
            print("[VoiceCall] Speaker toggle failed: \(error)")
        }
    }

    private func beginCall() async {
        let allowed = await speechRecognizer.requestPermissions()
        guard allowed, !Task.isCancelled, !callActive else { return }
        runtime.statusMessage = nil
        speechRecognizer.onUtteranceComplete = { text in
            turnTask = Task { await handleUtterance(text) }
        }
        speechRecognizer.onBargeIn = { handleBargeIn() }
        CallAudioSession.begin()
        speechRecognizer.continuousMode = true
        speechRecognizer.setListeningEnabled(true)
        // Start the engine NOW so the one-time voice-processing volume dip
        // happens at connect, not during her first line.
        speechRecognizer.startListening()
        callActive = true
        callStart = Date()
        VeloraAnalytics.voiceCallStarted(companionId: companion.id)
        turnTask = Task { await speakOpening() }
    }

    private func endCall() {
        if callActive, let start = callStart {
            VeloraAnalytics.voiceCallEnded(companionId: companion.id,
                durationSeconds: max(0, Int(Date().timeIntervalSince(start))))
            callStart = nil
        }
        turnTask?.cancel()
        runtime.stopSpeaking()
        speechRecognizer.continuousMode = false
        speechRecognizer.setListeningEnabled(false)
        speechRecognizer.stopListening()
        speechRecognizer.stopBargeInMonitor()
        callActive = false
        CallAudioSession.end()
    }

    private func endAndBack() {
        endCall()
        onBack()
    }

    private func handleBargeIn() {
        turnTask?.cancel()
        runtime.stopSpeaking()
        speechRecognizer.stopBargeInMonitor()
        speechRecognizer.isTTSPlaying = false
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if callActive { speechRecognizer.resumeListening() }
        }
    }

    @MainActor
    private func speakOpening() async {
        let account = AccountLocalCache.accountID
        let assistantId = max(FigmaChatMessage.nextId(), (messages.last?.id ?? 0) + 1)
        let priorMessages = messages.filter { $0.syncIncomplete != true }
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(""),
                                         time: FigmaChatMessage.currentTimeString(), syncIncomplete: true))

        var reply = ""
        let ok = await runtime.streamOpening(companion: companion, messages: priorMessages) { delta in
            reply += delta
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account)
        }
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
        if ok, !reply.isEmpty {
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account, completed: true)
            await speakAloud(reply, userInitiated: false)
        } else {
            messages.removeAll { $0.id == assistantId }
            // Say something. This branch used to just drop the placeholder, so
            // a failed greeting looked identical to a working call that had
            // gone quiet — no audio, no caption, nothing to act on (owner
            // report 2026-07-27). The Live screen already surfaced a reason.
            if runtime.statusMessage == nil {
                runtime.statusMessage = String(localized: "Couldn't connect just now — try leaving and re-entering.")
            }
        }
        if callActive { speechRecognizer.resumeListening() }
    }

    @MainActor
    private func handleUtterance(_ text: String) async {
        guard callActive, !runtime.isStreaming else { return }
        let account = AccountLocalCache.accountID
        // No pauseListening — mic stays open through the whole turn.

        let previousMessages = messages.filter { $0.syncIncomplete != true }
        let userId = max(FigmaChatMessage.nextId(), (messages.last?.id ?? 0) + 1)
        let assistantId = userId + 1
        messages.append(FigmaChatMessage(id: userId, fromUser: true, kind: .text(text), time: FigmaChatMessage.currentTimeString()))
        runtime.saveChatMessages(messages.filter { $0.syncIncomplete != true }, for: companion, expectedAccount: .some(account))
        messages.append(FigmaChatMessage(id: assistantId, fromUser: false, kind: .text(""),
                                         time: FigmaChatMessage.currentTimeString(), syncIncomplete: true))

        var reply = ""
        let delivered = await runtime.streamReply(
            companion: companion, messages: previousMessages, userText: text, requireDone: true
        ) { delta in
            reply += delta
            runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                    companion: companion, account: account)
        }
        guard !Task.isCancelled, AccountLocalCache.isStillCurrent(account) else { return }
        let completed = delivered && !reply.isEmpty
        if reply.isEmpty { reply = runtime.statusMessage ?? "I couldn't reply just now." }
        runtime.updateCallReply(&messages, id: assistantId, text: EmotionTags.strip(reply),
                                companion: companion, account: account, completed: completed)
        await speakAloud(reply)
        if callActive {
            speechRecognizer.resumeListening()
        }
    }

    /// Plays `rawReply` (still carrying emotion tags) aloud, with the barge-in
    /// monitor armed the whole time so the user can cut in mid-sentence.
    @MainActor
    private func speakAloud(_ rawReply: String, userInitiated: Bool = true) async {
        if let photoDescription = PhotoTag.extract(from: rawReply).description {
            Task { await runtime.generateChatPhotoDetached(for: companion, description: photoDescription) }
        }
        let spokenText = EmotionTags.strip(rawReply)
        // Nothing left to say once tags are stripped (e.g. the reply was just a
        // bare "[happy]") — skip TTS entirely rather than sending empty text.
        guard !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        // Mic stays OPEN during playback (owner decision 2026-07-17): AEC
        // subtracts her voice from the mic feed and the recognizer's
        // echo-text filter drops any leakage — no pause/tail/restart gap.
        speechRecognizer.currentSpokenText = spokenText
        speechRecognizer.isTTSPlaying = true
        // Watches for the first non-zero amplitude — the moment her voice
        // actually leaves the speaker — and opens the barge-in protection
        // window there. isTTSPlaying is set before synthesis, seconds too
        // early to protect the opening of the line.
        let audioStartWatcher = Task { @MainActor in
            while !Task.isCancelled {
                if runtime.ttsAmplitude > 0 {
                    speechRecognizer.noteTTSAudioStarted()
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        await runtime.speak(spokenText, companion: companion, userInitiated: userInitiated)
        audioStartWatcher.cancel()
        speechRecognizer.isTTSPlaying = false
        // currentSpokenText intentionally kept — see Live2D speakAloud note.
    }
}

/// Shown inside a live call when the monthly voice allowance is spent and the
/// Energy wallet can't cover the overage. Without it the call simply went
/// mute — the only clue was an English "Not enough Energy." status line, and
/// on the Live screen not even that (owner report 2026-07-28).
private struct OutOfEnergyNotice: View {
    let onTopUp: () -> Void

    var body: some View {
        Button(action: onTopUp) {
            HStack(spacing: 8) {
                Image(systemName: "bolt.slash.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeloraPalette.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not enough Energy")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Top up Energy to keep talking")
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(VeloraPalette.muted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(VeloraPalette.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(VeloraPalette.orange.opacity(0.35)))
        }
        .buttonStyle(.plain)
    }
}

/// Scopes the quiet "call volume" audio session to actual calls. voiceChat
/// mode buys system AEC (echo cancellation for barge-in), but iOS caps its
/// loudness well below media playback — so it must never stay on app-wide.
/// Recording session for chat dictation. Separate from `CallAudioSession`:
/// dictation wants plain input plus normal media playback, not the
/// speaker-forward echo-cancelled call route.
enum DictationAudioSession {
    static func begin() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            print("[DictationAudioSession] begin failed: \(error)")
        }
    }

    /// Back to plain playback so chat TTS keeps its media-level volume.
    static func end() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            print("[DictationAudioSession] end failed: \(error)")
        }
    }
}

enum CallAudioSession {
    static func begin() {
        let session = AVAudioSession.sharedInstance()
        do {
            // videoChat, not voiceChat. Both give the system echo canceller,
            // but voiceChat applies the handset call-volume curve — output was
            // inaudible even at max device volume, which is why the TTS gain
            // was pushed to +14. That louder source is exactly what floods the
            // canceller and leaves echo the text filter can't catch. videoChat
            // is the speaker-forward variant: same cancellation, media-level
            // loudness, so the gain can come back down (owner report
            // 2026-07-27).
            try session.setCategory(
                .playAndRecord,
                mode: .videoChat,
                options: [.defaultToSpeaker, .allowBluetoothHFP]
            )
            try session.overrideOutputAudioPort(.speaker)
            try session.setActive(true)
        } catch {
            print("[CallAudioSession] begin failed: \(error)")
        }
    }

    /// Back to plain media playback so chat-bubble TTS is loud again.
    static func end() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            print("[CallAudioSession] end failed: \(error)")
        }
    }
}

/// Seven-bar voice waveform for the call screen: bars ride the live TTS
/// amplitude while the companion speaks and settle into a gentle idle pulse
/// the rest of the time.
private struct CallWaveform: View {
    let runtime: VeloraRuntimeState

    private static let barScales: [CGFloat] = [0.55, 0.85, 1.0, 0.75, 0.95, 0.65, 0.8]

    var body: some View {
        TimelineView(.animation) { context in
            let amplitude = CGFloat(min(max(runtime.ttsAmplitude, 0), 1))
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<Self.barScales.count, id: \.self) { index in
                    let idle = 2.5 + 2.5 * CGFloat(sin(t * 2.2 + Double(index) * 0.9))
                    let height = 6 + idle + 30 * amplitude * Self.barScales[index]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(index % 2 == 1 ? VeloraPalette.primary : Color.white.opacity(0.9))
                        .frame(width: 4, height: height)
                }
            }
            .frame(height: 40)
        }
    }
}

private struct VideoStatusPanel: View {
    @Query(sort: \VideoGenerationRecord.createdAt, order: .reverse)
    private var records: [VideoGenerationRecord]

    var body: some View {
        let recent = Array(records.filter { $0.accountID == AccountLocalCache.accountID }.prefix(3))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Video Status")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.75))
                ForEach(recent, id: \.id) { record in
                    HStack(spacing: 10) {
                        Image(systemName: icon(for: record.status))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(color(for: record.status))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.prompt)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("\(record.status.capitalized) · \(record.progressPct)% · \(record.duration)s")
                                .font(.system(size: 10))
                                .foregroundStyle(VeloraPalette.muted)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.white.opacity(0.08)))
                }
            }
        }
    }

    private func icon(for status: String) -> String {
        switch status {
        case "done": return "checkmark"
        case "failed": return "exclamationmark.triangle"
        case "processing": return "wand.and.stars"
        default: return "clock"
        }
    }

    private func color(for status: String) -> Color {
        switch status {
        case "done": return VeloraPalette.green
        case "failed": return VeloraPalette.destructive
        case "processing": return VeloraPalette.cyan
        default: return VeloraPalette.orange
        }
    }
}

/// One-shot View-layer handoff, MeProCard price tap -> PaywallScreen
/// (fix 2026-12-10 #9): which plan the user tapped (0 = Yearly,
/// 1 = Monthly, matching PaywallPlan.seed order). The paywall consumes
/// it on appear and resets it to 0, so every other paywall open keeps
/// the Yearly default. No navigation/enum/signature change — the router
/// still only sees `.subscription`.
@MainActor
private enum PaywallPlanHandoff {
    static var initialSelectedPlan = 0
}

private struct PaywallScreen: View {
    let runtime: VeloraRuntimeState
    let onClose: () -> Void
    let onTopUp: () -> Void
    var showsCurrentPlan = false
    // Velora has one paid tier, Pro, billed monthly or yearly.
    @State private var selected = 0
    @State private var showsAppleSubscriptions = false

    @State private var recordedOffer = false

    private var showsPurchaseOptions: Bool {
        !showsCurrentPlan || runtime.tier != .pro || runtime.isTrialPro
    }

    private var plans: [PaywallPlan] {
        PaywallPlan.seed(
            yearlyPrice: runtime.displayPrice(for: IAPProductCatalog.proYearly) ?? "—",
            monthlyPrice: runtime.displayPrice(for: IAPProductCatalog.proMonthly) ?? "—"
        )
    }

    private let proBenefits: [String] = [
        "Unlock her bolder, more intimate side. She takes the lead with Pro.",
        "Unlimited messages",
        "240 voice replies a month",
        "60 images a month",
        "600 Energy / month"
    ]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                header
                if showsCurrentPlan {
                    subscriptionStatusView
                }
                benefitsView
                if showsPurchaseOptions {
                    if let reset = runtime.chatReset {
                        VStack(spacing: 4) {
                            Text("Free messages reset at")
                            Text(reset.formatted(date: .abbreviated, time: .shortened))
                        }
                        .font(VeloraRedesign.sans(14, .bold))
                        .foregroundStyle(VeloraRedesign.text)
                        .padding(.top, 12)
                    }
                    if AccountLocalCache.isGuestLocal {
                        Text("Unlimited text works as a guest. Sign in with Apple to use Energy, voice replies and images.")
                            .font(VeloraRedesign.sans(14, .medium))
                            .foregroundStyle(VeloraRedesign.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 12)
                    }
                    plansView.onAppear {
                        guard !recordedOffer else { return }
                        recordedOffer = true
                        VeloraAnalytics.paywallViewed(source: showsCurrentPlan ? "subscription" : (runtime.chatReset == nil ? "upgrade" : "chat_limit"))
                    }
                    cta
                }
                if showsCurrentPlan {
                    manageSubscriptionButton
                    if !showsPurchaseOptions {
                        restorePurchasesButton
                    }
                }
            }
        }
        .manageSubscriptionsSheet(isPresented: $showsAppleSubscriptions)
        // Ambient base (Midnight Rose reskin 2026-12-10, same as
        // Companions home / Chats / Create / Live).
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        // Consume the MeProCard plan handoff (fix 2026-12-10 #9): a
        // price tap pre-selects that plan; every other open keeps the
        // Yearly default (handoff resets to 0 after being read).
        .onAppear {
            selected = PaywallPlanHandoff.initialSelectedPlan
            PaywallPlanHandoff.initialSelectedPlan = 0
        }
    }

    private var manageSubscriptionButton: some View {
        Button {
            showsAppleSubscriptions = true
        } label: {
            Label("Manage Apple Subscription", systemImage: "arrow.up.right")
                .font(VeloraRedesign.sans(14, .bold))
                .foregroundStyle(VeloraRedesign.text)
                .frame(maxWidth: .infinity, minHeight: 48)
                .veloraPanel(in: Capsule())
        }
        .buttonStyle(VeloraPressButtonStyle())
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
    }

    /// My Subscription status: current plan and period end when the
    /// backend/StoreKit supplied one. No date is shown when unknown.
    private var subscriptionStatusView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Current plan")
                    .font(VeloraRedesign.sans(14, .semibold))
                    .foregroundStyle(VeloraRedesign.textSecondary)
                Spacer()
                Text(runtime.planBadgeText)
                    .font(VeloraRedesign.sans(14, .bold))
                    .foregroundStyle(VeloraRedesign.text)
            }
            if let statusDateText {
                Text(statusDateText)
                    .font(VeloraRedesign.sans(13, .medium))
                    .foregroundStyle(VeloraRedesign.textSecondary)
            }
        }
        .padding(16)
        .veloraGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 20)
    }

    private var statusDateText: String? {
        let format: (Date) -> String = { $0.formatted(date: .abbreviated, time: .omitted) }
        if runtime.isTrialPro, let trialExpiresAt = runtime.trialExpiresAt, trialExpiresAt > .now {
            return String(localized: "Trial ends \(format(trialExpiresAt))")
        }
        if runtime.tier == .pro, let subscriptionExpiresAt = runtime.subscriptionExpiresAt {
            return String(localized: "Renews or expires on \(format(subscriptionExpiresAt))")
        }
        return nil
    }

    private var restorePurchasesButton: some View {
        Button {
            Task { await runtime.restorePurchases() }
        } label: {
            Label("Restore Purchases", systemImage: "arrow.clockwise")
                .font(VeloraRedesign.sans(14, .bold))
                .foregroundStyle(VeloraRedesign.text)
                .frame(maxWidth: .infinity, minHeight: 48)
                .veloraPanel(in: Capsule())
        }
        .buttonStyle(VeloraPressButtonStyle())
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    private var benefitsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(proBenefits, id: \.self) { benefit in
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(VeloraRedesign.rose)
                    Text(LocalizedStringKey(benefit))
                        .font(.system(size: 14))
                        .foregroundStyle(VeloraRedesign.text)
                    Spacer()
                }
            }
        }
        .padding(16)
        .veloraGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: VeloraRedesign.shadowViolet.opacity(0.25), radius: 12, x: 0, y: 4)
        .padding(.horizontal, 16)
        .padding(.top, 20)
    }

    // No colored banner: the old purple gradient block clashed with the
    // unified gray theme and, combined with ignoring the top safe area, put
    // the crown behind the Dynamic Island. Content now respects the safe
    // area on the plain gray background; the small gradient crown badge and
    // the pink CTA are the only accents.
    private var header: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 10) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(VeloraPalette.premiumGradient, in: RoundedRectangle(cornerRadius: 16))
                    .background(RoundedRectangle(cornerRadius: 16).fill(VeloraRedesign.topGloss))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(VeloraRedesign.glassRim, lineWidth: 1))
                    .shadow(color: VeloraRedesign.shadowRose.opacity(0.45), radius: 24, x: 0, y: 6)
                Text(showsCurrentPlan ? LocalizedStringKey("My Subscription") : LocalizedStringKey("Unlock the Full Experience"))
                    .font(.system(size: 22, weight: .bold, design: .serif))
                    .foregroundStyle(VeloraRedesign.text)
                    .multilineTextAlignment(.center)
                (showsCurrentPlan ? Text(runtime.planBadgeText) : Text("Deepen your connection — no limits"))
                    .font(.system(size: 13))
                    .foregroundStyle(VeloraRedesign.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 28)

            Button(action: onClose) {
                VeloraHeaderIcon(symbol: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(.top, 8)
            .padding(.trailing, 16)
        }
    }

    private var plansView: some View {
        HStack(spacing: 12) {
            ForEach(Array(plans.enumerated()), id: \.element.id) { index, plan in
                Button {
                    selected = index
                } label: {
                    VStack(spacing: 6) {
                        if let badge = plan.badge {
                            Text(LocalizedStringKey(badge))
                                .font(.system(size: 9, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .frame(height: 18)
                                .background(VeloraPalette.primary, in: Capsule())
                        } else {
                            Color.clear.frame(height: 18)
                        }
                        Text(LocalizedStringKey(plan.name))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(VeloraRedesign.text)
                        Text(plan.price)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(selected == index ? VeloraRedesign.champagne : VeloraRedesign.text)
                        Text(LocalizedStringKey(plan.sub))
                            .font(.system(size: 11))
                            .foregroundStyle(VeloraRedesign.textSecondary)
                        Text(LocalizedStringKey(plan.billingNote))
                            .font(.system(size: 10))
                            .foregroundStyle(VeloraRedesign.textMuted)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    // Gold Pro card (Midnight Rose reskin 2026-12-10): the
                    // selected plan is the gold card — gold gradient border
                    // + top gloss + champagne tint + gold glow. Unselected
                    // plans stay liquid glass. Prices come from StoreKit
                    // unchanged ($14.99 / $119.99 via the product catalog).
                    .background(
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(selected == index ? VeloraRedesign.champagne.opacity(0.12) : Color.white.opacity(0.05))
                            if selected == index {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(VeloraRedesign.topGloss)
                            }
                        }
                    )
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(selected == index ? VeloraRedesign.upgradeGradient : VeloraRedesign.glassRim, lineWidth: selected == index ? 2 : 1))
                    .shadow(color: selected == index ? Color(hex: 0xdda653).opacity(0.45) : VeloraRedesign.shadowViolet.opacity(0.25), radius: selected == index ? 20 : 12, x: 0, y: 4)
                }
                .buttonStyle(VeloraPressButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
    }

    /// Renewal terms + the two links Apple requires on any screen that sells
    /// an auto-renewing subscription. StoreKit supplies the real trial length
    /// from the product's introductory offer, so the copy stays correct even
    /// if the offer is changed in App Store Connect later.
    private var subscriptionTerms: some View {
        VStack(spacing: 6) {
            Text(renewalTermsText)
                .font(.system(size: 10))
                .foregroundStyle(VeloraRedesign.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Link("Terms of Use", destination: URL(string: "https://www.velora.black/terms.html")!)
                Link("Privacy Policy", destination: URL(string: "https://www.velora.black/privacy.html")!)
                Button("Restore") { Task { await runtime.restorePurchases() } }
                    .buttonStyle(.plain)
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(VeloraRedesign.textMuted)
        }
        .padding(.horizontal, 20)
    }

    private var renewalTermsText: String {
        let plan = plans[selected]
        guard runtime.isStoreProductAvailable(plan.productId) else {
            return String(localized: "Loading current price and subscription terms from the App Store.")
        }
        // "year"/"month" are translated as standalone words; plan.price is a
        // StoreKit-formatted currency string and is not itself translatable.
        let period = plan.productId == IAPProductCatalog.proYearly
            ? String(localized: "year")
            : String(localized: "month")
        let trial = runtime.introductoryTrialDescription(for: plan.productId)
        if trial.isEmpty {
            let baseTemplate = String(localized: "Payment is charged to your Apple Account at confirmation of purchase. The subscription renews automatically for %@ per %@ unless cancelled at least 24 hours before the end of the current period. Manage or cancel in your Apple Account settings.")
            return String(format: baseTemplate, plan.price, period)
        }
        // Trial-eligible: only the trial-end charge sentence applies, so
        // the renewal terms must not also claim payment at confirmation.
        let renewalTemplate = String(localized: "The subscription renews automatically for %@ per %@ unless cancelled at least 24 hours before the end of the current period. Manage or cancel in your Apple Account settings.")
        return "\(trial) \(String(format: renewalTemplate, plan.price, period))"
    }

    private var cta: some View {
        VStack(spacing: 12) {
            PrimaryButton(action: {
                Task {
                    if await runtime.purchase(productId: plans[selected].productId) {
                        onClose()
                    }
                }
            }) {
                Label(runtime.isPurchasing ? "Processing..." : "Start Pro", systemImage: "crown.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(height: 56)
            }
            .disabled(runtime.isPurchasing || !runtime.isStoreProductAvailable(plans[selected].productId))
            .shadow(color: VeloraRedesign.shadowRose.opacity(0.35), radius: 32)
            // App Store Review Guideline 3.1.2 requires the purchase screen
            // itself to state the renewal terms and link the EULA and privacy
            // policy. The old line ("Cancel anytime · No commitment") named
            // none of it and reads as if the plan does not auto-renew, which
            // is a standard first-submission rejection.
            subscriptionTerms
            Button(action: onClose) {
                Text("Continue with the free plan")
                    .font(.system(size: 13))
                    .foregroundStyle(VeloraRedesign.textMuted)
                    .underline()
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            GlassPanel {
                HStack(spacing: 12) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(VeloraRedesign.champagne)
                        .frame(width: 40, height: 40)
                        .background(VeloraRedesign.champagne.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(VeloraRedesign.champagne.opacity(0.30)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Top up Energy")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(VeloraRedesign.text)
                        if let price = runtime.displayPrice(for: IAPProductCatalog.coinPackTiny) {
                            Text("100 Energy for \(price) — unlock photos & gifts")
                                .font(.system(size: 11))
                                .foregroundStyle(VeloraRedesign.textSecondary)
                        } else {
                            Text("Loading current Energy price from the App Store…")
                                .font(.system(size: 11))
                                .foregroundStyle(VeloraRedesign.textSecondary)
                        }
                    }
                    Spacer()
                    // Opens the Energy store rather than silently charging for
                    // the smallest pack (the old behavior bought coinPackTiny
                    // directly with no product choice shown).
                    Button(action: onTopUp) {
                        Text("Top up")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeloraRedesign.energyText)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .legacyButtonDecoration { label in
                                label.background(VeloraRedesign.energyGradient, in: Capsule())
                                    .background(Capsule().fill(VeloraRedesign.topGloss))
                                    .overlay(Capsule().stroke(VeloraRedesign.glassRim, lineWidth: 1))
                            }
                    }
                    .nativeProminentGlassButton(tint: VeloraRedesign.champagne, legacy: VeloraPressButtonStyle())
                }
                .padding(16)
            }
            if let status = runtime.statusMessage {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraRedesign.textMuted)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 32)
    }
}

private struct PaywallPlan: Identifiable {
    let id: Int
    let name: String
    let price: String
    let sub: String
    let badge: String?
    let productId: String
    let billingNote: String

    // Yearly first — it's the promoted default.
    static func seed(
        yearlyPrice: String,
        monthlyPrice: String
    ) -> [PaywallPlan] {
        [
        PaywallPlan(
            id: 0,
            name: "Yearly",
            price: yearlyPrice,
            sub: "/ year",
            badge: "BEST VALUE",
            productId: IAPProductCatalog.proYearly,
            billingNote: "Billed annually"
        ),
        PaywallPlan(
            id: 1,
            name: "Monthly",
            price: monthlyPrice,
            sub: "/ month",
            badge: nil,
            productId: IAPProductCatalog.proMonthly,
            billingNote: "Cancel anytime"
        )
        ]
    }
}

private struct CreditsStoreScreen: View {
    let runtime: VeloraRuntimeState
    let onBack: () -> Void

    private let packs = IAPLocalizedCatalog.packs

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                FigmaBackHeader(
                    title: "Energy",
                    subtitle: "\(runtime.coinBalance) available",
                    systemImage: "bolt.fill",
                    onBack: onBack
                )

                GlassPanel {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Use Energy for images, gifts, outfits, and extra voice time.")
                            .font(.system(size: 13))
                            .foregroundStyle(VeloraPalette.muted)
                            .lineSpacing(3)
                        HStack(spacing: 8) {
                            CreditRulePill("Play voice", "\(IAPProductCatalog.extraTTSMessageCost)")
                            CreditRulePill("HD image", "\(IAPProductCatalog.premiumImageCost)")
                        }
                    }
                    .padding(16)
                }
                .padding(.horizontal, 16)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    ForEach(packs, id: \.id) { pack in
                        let isProductAvailable = runtime.isStoreProductAvailable(pack.id)
                        Button {
                            Task { _ = await runtime.purchase(productId: pack.id) }
                        } label: {
                            CreditPackCard(
                                pack: pack,
                                displayPrice: runtime.displayPrice(for: pack.id) ?? "—",
                                isPurchasing: runtime.isPurchasing,
                                isProductAvailable: isProductAvailable
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(runtime.isPurchasing || !isProductAvailable)
                    }
                }
                .padding(.horizontal, 16)

                if let status = runtime.statusMessage {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
    }
}

private struct SavedCompanionsScreen: View {
    let companions: [CompanionProfile]
    let onBack: () -> Void
    let onSelect: (CompanionProfile) -> Void

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                FigmaBackHeader(
                    title: "Saved Companions",
                    subtitle: "\(companions.count) saved",
                    systemImage: "heart.fill",
                    onBack: onBack
                )

                if companions.isEmpty {
                    GlassPanel {
                        VStack(spacing: 10) {
                            Image(systemName: "heart")
                                .font(.system(size: 28, weight: .medium))
                                .foregroundStyle(VeloraPalette.primary)
                            Text("No saved companions yet")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("Tap the heart on a companion profile to keep them here.")
                                .font(.system(size: 12))
                                .foregroundStyle(VeloraPalette.muted)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    }
                    .padding(.horizontal, 16)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ForEach(companions) { companion in
                            Button {
                                onSelect(companion)
                            } label: {
                                CompanionGridCard(companion: companion)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
    }
}

/// Dedicated creations page (owner decision 2026-07-17): the Me-page grid
/// duplicated the "Created" stat tile, so the tile is now the sole entry.
private struct MyCreationsScreen: View {
    let companions: [CompanionProfile]
    let onBack: () -> Void
    let onSelect: (CompanionProfile) -> Void
    let onCreate: () -> Void

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                FigmaBackHeader(
                    title: "My Creations",
                    subtitle: "\(companions.count) created",
                    systemImage: "sparkles",
                    onBack: onBack
                )
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(companions) { companion in
                        Button {
                            onSelect(companion)
                        } label: {
                            CreationCard(companion: companion)
                        }
                        .buttonStyle(.plain)
                    }
                    Button(action: onCreate) {
                        AddCreationCard()
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
    }
}

private struct OutfitsScreen: View {
    let runtime: VeloraRuntimeState
    let companion: CompanionProfile
    let onBack: () -> Void

    private var outfits: [OutfitCard] {
        [OutfitCard(product: nil, subtitle: "Default look", owned: true)]
            + IAPLocalizedCatalog.permanentUnlocks.map {
                OutfitCard(product: $0, subtitle: $0.id.contains("story") ? "Story content pack" : "Premium role skin", owned: false)
            }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                FigmaBackHeader(
                    title: "Purchased Outfits",
                    subtitle: "\(companion.callName)'s looks",
                    systemImage: "shippingbox.fill",
                    onBack: onBack
                )

                ForEach(outfits) { outfit in
                    GlassPanel {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14)
                                    .fill(VeloraPalette.premiumGradient)
                                Image(systemName: outfit.locked ? "lock.fill" : "checkmark")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(outfit.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text(outfit.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(VeloraPalette.muted)
                            }
                            Spacer()
                            if outfit.owned {
                                Text("Owned")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(VeloraPalette.green)
                            } else if let product = outfit.product {
                                Button {
                                    Task { _ = await runtime.purchase(productId: product.id) }
                                } label: {
                                    Text(product.displayPrice)
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(VeloraPalette.background)
                                        .padding(.horizontal, 10)
                                        .frame(height: 30)
                                        .legacyButtonDecoration { $0.background(VeloraPalette.cyanGradient, in: Capsule()) }
                                }
                                .nativeProminentGlassButton(tint: VeloraPalette.cyan, legacy: PlainButtonStyle())
                            }
                        }
                        .padding(14)
                    }
                    .padding(.horizontal, 16)
                }

                if let status = runtime.statusMessage {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
    }
}

private struct OutfitCard: Identifiable {
    let product: IAPProductCatalog.DisplayInfo?
    let subtitle: String
    let owned: Bool

    var id: String { product?.id ?? "default-midnight-satin" }
    var title: String { product?.title ?? "Midnight Satin" }
    var locked: Bool { !owned }
}

private struct CreditRulePill: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(VeloraPalette.cyan)
            // `title` is a String, not a string literal — Text(String) always
            // renders verbatim with no localization lookup, regardless of what
            // exists in the String Catalog. Wrapping it forces the lookup,
            // same pattern already used elsewhere in this file (e.g. proBenefits).
            Text(LocalizedStringKey(title))
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(VeloraPalette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08)))
    }
}

private struct CreditPackCard: View {
    let pack: IAPProductCatalog.DisplayInfo
    let displayPrice: String
    let isPurchasing: Bool
    let isProductAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VeloraPalette.background)
                    .frame(width: 30, height: 30)
                    .background(VeloraPalette.cyanGradient, in: Circle())
                Spacer()
                if let badge = pack.badge {
                    Text(badge)
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(VeloraPalette.primary, in: Capsule())
                }
            }
            Text(LocalizedStringKey(pack.title))
                .font(.system(size: 14, weight: .bold, design: .serif))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.78)
            Text(displayPrice)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(VeloraPalette.cyan)
            Text(isPurchasing ? "Processing..." : (isProductAvailable ? "Buy" : "Loading App Store…"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(VeloraPalette.background)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(VeloraPalette.cyanGradient, in: Capsule())
        }
        .padding(14)
        .frame(minHeight: 158, alignment: .top)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
    }
}

private struct EditCompanionSheet: View {
    let companion: CompanionProfile
    let runtime: VeloraRuntimeState
    let onSave: (CompanionProfile, PublicationAcceptance?) -> Void
    @State private var publicationPrompt: PublicationPrompt?

    private var requiresPublicReview: Bool {
        guard companion.isUserCreated else { return false }
        switch companion.publishState {
        case .published, .pendingReview: return true
        default: return false
        }
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dependencyContainer) private var dependencies
    @State private var editName: String = ""
    @State private var editVoiceId: String = ""
    @State private var editBackstory: String = ""
    @State private var editAvatar: CompanionAvatarSource = .bundledAsset(name: "avatar_placeholder")
    // Same three generation rules as the create flow (owner 2026-07-18):
    // no upload → free, generated image → free, uploaded photo → face-locked.
    // X peels: generated result → uploaded photo → original avatar.
    @State private var editPhotoItem: PhotosPickerItem?
    @State private var editUploadedImage: UIImage?
    @State private var faceLockAuthorized = false
    @State private var editUploadedSource: CompanionAvatarSource?
    @State private var editGeneratedSource: CompanionAvatarSource?
    /// Stable server asset ID of `editGeneratedSource`, saved onto the
    /// profile when the regenerated avatar is kept.
    @State private var editGeneratedReferenceAssetID: String?
    @State private var isRegeneratingAvatar = false
    @State private var isSaving = false
    @State private var saveError: String?

    /// Renaming is free while nobody else can see the character; once
    /// published the name is locked (owner decision 2026-07-16) — fans use
    /// nicknames instead. The owner/admin can always rename.
    private var canEditName: Bool {
        AdminAccess.isAdmin || (companion.isUserCreated && !companion.isPubliclyVisible)
    }

    /// Voice and avatar edits are paid features — free tier has no access.
    private var canEditPaidFeatures: Bool {
        runtime.tier != .free
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    avatarSection
                    nameSection
                    voiceSection
                    backstorySection
                    if let saveError {
                        Text(saveError)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: 0xff6b6b))
                    }
                }
                .padding(20)
            }
            .background(VeloraPalette.background)
            .navigationTitle("Edit \(companion.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(VeloraPalette.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(VeloraPalette.muted)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Saving…" : "Save") {
                        if requiresPublicReview {
                            publicationPrompt = PublicationPrompt(companionID: companion.id)
                        } else {
                            Task { await save(acceptance: nil) }
                        }
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(VeloraPalette.primary)
                    .disabled(isSaving)
                }
            }
        }
        .publicationConsent($publicationPrompt, companionID: companion.id) { acceptance in
            Task { await save(acceptance: acceptance) }
        }
        .onAppear {
            editName = companion.displayName
            editVoiceId = companion.voiceId
            editAvatar = companion.avatarSource
            let prompt = companion.systemPromptProfile
            if let range = prompt.range(of: "Backstory: ") {
                editBackstory = String(prompt[range.upperBound...])
                    .components(separatedBy: " Opening greeting:").first ?? ""
            } else if companion.isOfficial && !companion.isUserCreated {
                // Officials carry a hand-written prompt with no Backstory
                // marker — the admin edits the whole prompt as one text.
                editBackstory = prompt
            }
        }
        .onChange(of: editPhotoItem) { _, item in
            Task { await loadEditPhoto(from: item) }
        }
        .onDisappear {
            dependencies.ttsService.stop()
        }
    }

    /// Companion copy with the in-progress avatar, for live preview.
    private var previewCompanion: CompanionProfile {
        CompanionProfile(
            id: companion.id,
            displayName: companion.displayName,
            age: companion.age,
            subtitle: companion.subtitle,
            relationshipStyle: companion.relationshipStyle,
            personalityTags: companion.personalityTags,
            hobbies: companion.hobbies,
            systemPromptProfile: companion.systemPromptProfile,
            imageName: companion.imageName,
            avatarSource: editAvatar,
            roomScene: companion.roomScene,
            voiceId: companion.voiceId,
            isOfficial: companion.isOfficial,
            isUserCreated: companion.isUserCreated,
            isPremium: companion.isPremium,
            publishState: companion.publishState,
            remoteAvatarURL: companion.remoteAvatarURL,
            avatarReferenceAssetID: editAvatar == companion.avatarSource
                ? companion.avatarReferenceAssetID
                : editGeneratedReferenceAssetID
        )
    }

    private var avatarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Avatar")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VeloraPalette.muted)
            HStack(spacing: 16) {
                CompanionImage(companion: previewCompanion)
                    .frame(width: 96, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.12)))
                    .overlay(alignment: .topTrailing) {
                        if canEditPaidFeatures, !isRegeneratingAvatar, hasPeelableAvatarLayer {
                            Button(action: peelEditAvatarLayer) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 22, height: 22)
                                    .background(Color.black.opacity(0.55), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .padding(5)
                        }
                    }
                VStack(alignment: .leading, spacing: 8) {
                    if canEditPaidFeatures {
                        Button {
                            Task { await regenerateAvatar() }
                        } label: {
                            HStack(spacing: 6) {
                                if isRegeneratingAvatar {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(.white)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                                Text(isRegeneratingAvatar ? "Generating…" : "Regenerate")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .legacyButtonDecoration { $0.background(VeloraPalette.primary, in: Capsule()) }
                        }
                        .nativeProminentGlassButton(tint: VeloraPalette.primary, legacy: PlainButtonStyle())
                        .disabled(isRegeneratingAvatar)
                        if VeloraFeatureFlags.faceLockUploadEnabled {
                        FaceLockAuthorizationRow(authorized: $faceLockAuthorized)
                        PhotosPicker(selection: $editPhotoItem, matching: .images) {
                            HStack(spacing: 6) {
                                Image(systemName: "photo")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Upload Photo")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(Color.black.opacity(0.45), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!faceLockAuthorized)
                        .opacity(faceLockAuthorized ? 1 : 0.45)
                        if editUploadedImage != nil {
                            Text("Regenerate keeps this face.")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(VeloraPalette.cyan)
                        }
                        }
                        HStack(spacing: 4) {
                            Text("Uses your monthly image allowance, then")
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(VeloraPalette.cyan)
                            Text("\(IAPProductCatalog.standardImageCost)")
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                    } else {
                        proLockedBadge(text: "Avatar changes require Pro")
                    }
                }
                Spacer()
            }
        }
    }

    private var hasPeelableAvatarLayer: Bool {
        editGeneratedSource != nil || editUploadedSource != nil
    }

    /// X on the preview peels one layer: the generated result first (back to
    /// the uploaded photo if one is set, else the original avatar), then the
    /// uploaded photo (back to the original avatar).
    private func peelEditAvatarLayer() {
        if editGeneratedSource != nil {
            editGeneratedSource = nil
            editGeneratedReferenceAssetID = nil
            editAvatar = editUploadedSource ?? companion.avatarSource
        } else if let editUploadedSource {
            CompanionAvatarStore().deleteAvatar(editUploadedSource)
            self.editUploadedSource = nil
            editUploadedImage = nil
            editPhotoItem = nil
            editAvatar = companion.avatarSource
        }
    }

    @MainActor
    private func loadEditPhoto(from item: PhotosPickerItem?) async {
        guard let item else { return }
        let account = AccountLocalCache.accountID
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data) else {
                if AccountLocalCache.isStillCurrent(account) { saveError = "Could not read this image." }
                return
            }
            guard AccountLocalCache.isStillCurrent(account) else { return }
            let jpegData = image.jpegData(compressionQuality: 0.88) ?? data
            let source = try CompanionAvatarStore().saveAvatarData(jpegData, id: UUID().uuidString)
            // Picking a second photo without saving in between orphaned the
            // first one — every save writes a fresh UUID file, so the previous
            // pick is unreachable the moment this one lands.
            if let previous = editUploadedSource {
                CompanionAvatarStore().deleteAvatar(previous)
            }
            editUploadedImage = image
            editUploadedSource = source
            editGeneratedSource = nil
            editGeneratedReferenceAssetID = nil
            editAvatar = source
            saveError = nil
        } catch {
            if AccountLocalCache.isStillCurrent(account) {
                saveError = "Photo import failed: \(error.localizedDescription)"
            }
        }
    }

    /// Locked-state row for free users; tapping routes to the paywall.
    private func proLockedBadge(text: String) -> some View {
        Button {
            runtime.upgradePromptCount += 1
            dismiss()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text(text)
                    .font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(VeloraPalette.orange)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(VeloraPalette.orange.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(VeloraPalette.orange.opacity(0.35)))
        }
        .buttonStyle(.plain)
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VeloraPalette.muted)
            if canEditName {
                TextField("Character name", text: $editName)
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                    .padding(14)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10)))
            } else {
                HStack(spacing: 8) {
                    Text(companion.displayName)
                        .font(.system(size: 16))
                        .foregroundStyle(Color.white.opacity(0.55))
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(VeloraPalette.muted)
                }
                .padding(14)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08)))
                Text("Names are locked after publishing — people who follow this character keep the name they know. Use a nickname from the character menu instead.")
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted)
            }
        }
    }

    private var voiceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Voice")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VeloraPalette.muted)
            if canEditPaidFeatures {
                let females = VeloraTTSService.presetsForGender(.female)
                let males = VeloraTTSService.presetsForGender(.male)
                voiceRow(title: "Female", presets: females)
                voiceRow(title: "Male", presets: males)
                if editVoiceId != companion.voiceId {
                    Text("Switching voices is free — pick the one that feels right.")
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                }
            } else {
                proLockedBadge(text: "Voice changes require Pro")
            }
        }
    }

    private func voiceRow(title: LocalizedStringKey, presets: [VeloraTTSService.VoicePreset]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.50))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(presets) { preset in
                        Button {
                            editVoiceId = preset.voiceType
                            // Bundled sample preview; playSample stops any
                            // sample already playing, so taps never stack.
                            dependencies.ttsService.playSample(preset.sampleFile)
                        } label: {
                            VStack(spacing: 4) {
                                Text(preset.emoji)
                                    .font(.system(size: 20))
                                Text(preset.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(editVoiceId == preset.voiceType ? .white : VeloraPalette.muted)
                            }
                            .frame(width: 68, height: 62)
                            .background(
                                editVoiceId == preset.voiceType
                                    ? VeloraPalette.primary.opacity(0.25)
                                    : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 12)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12).stroke(
                                    editVoiceId == preset.voiceType
                                        ? VeloraPalette.primary
                                        : Color.white.opacity(0.10)
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var backstorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Backstory")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VeloraPalette.muted)
            TextEditor(text: $editBackstory)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 100)
                .padding(12)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10)))
        }
    }

    @MainActor
    private func regenerateAvatar() async {
        let account = AccountLocalCache.accountID
        isRegeneratingAvatar = true
        defer { isRegeneratingAvatar = false }
        // Uploaded photo present → face-locked to it; otherwise fall back to the
        // companion's CURRENT avatar so Regenerate keeps the same person.
        // Without this fallback the reference was nil for every companion whose
        // avatar the admin hadn't just re-picked (all 29 officials, whose avatars
        // are bundled assets), so regeneration had nothing identifying to work
        // from and fell through to a hardcoded prompt — regenerating Ren (male,
        // anime) returned a photorealistic woman (owner report 2026-08-07).
        // avatarReference resolves bundled/local/remote avatars alike.
        if editUploadedImage != nil, !faceLockAuthorized {
            saveError = String(localized: "Please confirm the photo authorization first.")
            return
        }
        var reference = editUploadedImage.flatMap { veloraResizedJPEGB64($0, maxDimension: 768) }
        var referenceAssetID: String?
        if reference == nil, let avatar = await runtime.avatarReference(for: previewCompanion) {
            reference = avatar.b64
            referenceAssetID = avatar.assetID
        }
        // Reference is either the (flag-gated, checkbox-authorized)
        // uploaded photo — no asset ID, original contract — or the
        // companion's own current avatar, which carries its server asset
        // ID when it is a server-generated avatar and otherwise keeps
        // the authorization-flag fallback.
        if let regenerated = await runtime.regenerateAvatar(for: previewCompanion, referenceB64: reference, faceLockAuthorized: reference != nil, referenceAssetID: referenceAssetID, expectedAccount: .some(account)) {
            guard AccountLocalCache.isStillCurrent(account) else { return }
            editGeneratedSource = regenerated.source
            editGeneratedReferenceAssetID = regenerated.referenceAssetID
            editAvatar = regenerated.source
            saveError = nil
        } else if AccountLocalCache.isStillCurrent(account) {
            saveError = runtime.statusMessage ?? "Avatar generation failed. Try again."
        }
    }

    @MainActor
    private func save(acceptance: PublicationAcceptance?) async {
        guard !requiresPublicReview || acceptance?.isCurrent == true else { return }
        let account = AccountLocalCache.accountID
        let trimmedName = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (canEditName && !trimmedName.isEmpty) ? trimmedName : companion.displayName

        // Owner pricing rule 2026-07-16: a voice switch is only committed
        // once the voice allowance (or Energy) actually covers it.
        if editVoiceId != companion.voiceId {
            isSaving = true
            let paid = await runtime.chargeVoiceSwitch()
            isSaving = false
            guard AccountLocalCache.isStillCurrent(account) else { return }
            guard paid else {
                saveError = runtime.statusMessage ?? "Couldn't charge the voice change."
                return
            }
        }

        let updated = CompanionProfile(
            id: companion.id,
            displayName: finalName,
            age: companion.age,
            subtitle: companion.subtitle,
            relationshipStyle: companion.relationshipStyle,
            personalityTags: companion.personalityTags,
            hobbies: companion.hobbies,
            systemPromptProfile: updatedPrompt(name: finalName),
            imageName: companion.imageName,
            avatarSource: editAvatar,
            roomScene: companion.roomScene,
            voiceId: editVoiceId,
            isOfficial: companion.isOfficial,
            isUserCreated: companion.isUserCreated,
            isPremium: companion.isPremium,
            publishState: companion.publishState,
            remoteAvatarURL: editAvatar == companion.avatarSource ? companion.remoteAvatarURL : nil,
            // The saved ID must always describe the avatar being saved:
            // unchanged avatar keeps its ID, a kept regeneration carries
            // the new generation's ID, anything else (uploaded photo)
            // clears it so no stale ID outlives its avatar.
            avatarReferenceAssetID: editAvatar == companion.avatarSource
                ? companion.avatarReferenceAssetID
                : (editGeneratedSource != nil && editAvatar == editGeneratedSource
                    ? editGeneratedReferenceAssetID
                    : nil)
        )
        // Owner rule 2026-08-03: replacing a local avatar shouldn't leave the
        // old file behind on disk. editGeneratedSource/editUploadedSource are
        // cleaned up as they're peeled (see peelEditAvatarLayer); this covers
        // the case where the companion's *original* avatar is what's being
        // replaced by whatever ended up in editAvatar.
        // Delete AFTER the save lands: doing it first meant a failed/rejected
        // save left the profile pointing at a file that was already gone.
        let replaced = companion.avatarSource
        onSave(updated, acceptance)
        if replaced != editAvatar {
            CompanionAvatarStore().deleteAvatar(replaced)
        }
        dismiss()
    }

    private func updatedPrompt(name: String) -> String {
        let publishedPrompt: String? = if case let .published(_, id, _) = companion.publishState {
            runtime.publicCompanions.first { $0.id == id }?.promptProfile
        } else {
            nil
        }
        return companion.systemPromptForEdit(name: name, backstory: editBackstory, publishedPrompt: publishedPrompt)
    }
}

/// Velora-styled memory center (redesigned 2026-07-17 — the old screen
/// embedded the light-themed ChatX MemoryListView, which clashed with the
/// gray theme).
private struct MemoryCenterScreen: View {
    let companion: CompanionProfile
    let namespace: String?
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            FigmaBackHeader(
                title: "Memories",
                subtitle: "What \(companion.callName) remembers about you",
                systemImage: "book.fill",
                onBack: onBack
            )
            if let namespace {
                VeloraMemoryList(companionId: companion.id, namespace: namespace)
                    .id(namespace)
            } else {
                Text("Connect your account to manage memories.")
                Spacer()
            }
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
    }
}

private struct VeloraMemoryList: View {
    private let companionId: String
    private let namespace: String

    @Query private var stored: [StoredMemoryItem]
    @Environment(\.modelContext) private var context
    @State private var editor: MemoryDraft?
    @State private var deletingID: UUID?
    @State private var localError = false
    @State private var sync = CompanionMemorySync.shared
    @State private var showDeleteAllAlert = false

    init(companionId: String, namespace: String) {
        self.companionId = companionId
        self.namespace = namespace
        _stored = Query(
            filter: #Predicate<StoredMemoryItem> { $0.namespace == namespace },
            sort: \.updatedAt,
            order: .reverse
        )
    }

    private var visible: [StoredMemoryItem] { stored.filter { !$0.pendingDeletion } }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                syncStatus
                if visible.isEmpty {
                    emptyState
                } else {
                    countHeader
                    ForEach(visible, id: \.id) { item in
                        memoryCard(item)
                    }
                }
                addButton
                Spacer(minLength: 40)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
        .onAppear { sync.refresh(companionId) }
        .sheet(item: $editor) { draft in
            MemoryEditor(draft: draft) { text in
                save(draft: draft, text: text)
            }
        }
        .alert("Delete memory?", isPresented: Binding(
            get: { deletingID != nil }, set: { if !$0 { deletingID = nil } }
        ), presenting: deletingID) { id in
            Button("Delete", role: .destructive) { remove(visible.filter { $0.id == id }) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn't save changes on this device.", isPresented: $localError) {
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder private var syncStatus: some View {
        if AccountLocalCache.isGuestLocal {
            Text("Guest memories stay on this device until sign-in.").foregroundStyle(VeloraPalette.muted)
        } else if sync.active.contains(namespace) {
            ProgressView().accessibilityLabel(Text("Syncing memories"))
        } else if sync.failed.contains(namespace) || stored.contains(where: { $0.pendingRevision != nil }) {
            HStack {
                Text("Memory sync incomplete. Other devices may still show old memories.")
                    .foregroundStyle(VeloraPalette.muted)
                Spacer()
                Button("Retry") { sync.refresh(companionId) }
                    .foregroundStyle(VeloraPalette.primary)
            }
            .font(.footnote)
        }
    }

    private var countHeader: some View {
        HStack {
            Text("\(visible.count) \(visible.count == 1 ? "MEMORY" : "MEMORIES")")
                .font(.system(size: 10.5, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(VeloraPalette.muted)
            Spacer()
            Button {
                showDeleteAllAlert = true
            } label: {
                Text("Delete All")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(VeloraPalette.destructive)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
        .alert("Delete all memories?", isPresented: $showDeleteAllAlert) {
            Button("Delete All", role: .destructive) { remove(visible) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything this companion remembers about you will be erased. This cannot be undone.")
        }
    }

    private func memoryCard(_ item: StoredMemoryItem) -> some View {
        let content = CompanionMemory(storedText: item.text)
        return HStack(spacing: 8) {
            Button {
                editor = MemoryDraft(id: item.id, content: content)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    if content.kind != .fact {
                        Text(content.subject).font(.subheadline.bold())
                    }
                    Text(content.value)
                        .font(.system(size: 14))
                        .foregroundStyle(.white)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Text(content.kind.label)
                        if item.source == "auto" { Text("Auto-remembered") }
                        Text(item.updatedAt, style: .relative)
                    }
                    .font(.caption)
                    .foregroundStyle(VeloraPalette.muted)
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint(Text("Edit Memory"))
            Button(role: .destructive) { deletingID = item.id } label: {
                Image(systemName: "trash")
                    .foregroundStyle(VeloraPalette.destructive)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Delete"))
        }
        .buttonStyle(.plain)
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.08)))
    }

    private var addButton: some View {
        Button {
            editor = MemoryDraft()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                Text("Add a memory")
                    .font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(VeloraPalette.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(VeloraPalette.primary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5]))
            )
        }
        .buttonStyle(.plain)
        .padding(.top, 6)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(VeloraPalette.primary)
                .frame(width: 64, height: 64)
                .background(VeloraPalette.primary.opacity(0.12), in: Circle())
            Text("No memories yet")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            Text("Keep chatting — important things about you are remembered automatically. You can also add one yourself.")
                .font(.system(size: 12))
                .foregroundStyle(VeloraPalette.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.07)))
    }

    private func save(draft: MemoryDraft, text: String) {
        guard AccountLocalCache.memoryNamespace(companionID: companionId) == namespace else { return }
        let item: StoredMemoryItem
        if draft.content != nil {
            guard let existing = visible.first(where: { $0.id == draft.id }) else { localError = true; return }
            item = existing
            if item.text != text { sync.invalidate(namespace, previous: [item.text], ids: [item.id]) }
            item.text = text
            item.updatedAt = .now
            item.source = "user"
        } else {
            item = StoredMemoryItem(id: draft.id, text: text, namespace: namespace, source: "user")
            context.insert(item)
        }
        do { try sync.stage([item], for: companionId) }
        catch { localError = true }
    }

    private func remove(_ items: [StoredMemoryItem]) {
        guard AccountLocalCache.memoryNamespace(companionID: companionId) == namespace else { return }
        do { try sync.stage(items, for: companionId, deleting: true) }
        catch { localError = true }
    }
}

private struct MemoryDraft: Identifiable {
    var id = UUID()
    var content: CompanionMemory?
}

private extension CompanionMemory.Kind {
    var label: LocalizedStringKey {
        switch self {
        case .fact: "Memory"
        case .signal: "Secret signal"
        case .choice: "Shared choice"
        case .date: "Important date"
        }
    }
}

private struct MemoryEditor: View {
    let draft: MemoryDraft
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: CompanionMemory.Kind
    @State private var subject: String
    @State private var value: String
    @State private var day: Date

    private static var dayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    init(draft: MemoryDraft, onSave: @escaping (String) -> Void) {
        self.draft = draft
        self.onSave = onSave
        let value = draft.content?.value ?? ""
        _kind = State(initialValue: draft.content?.kind ?? .fact)
        _subject = State(initialValue: draft.content?.subject ?? "")
        _value = State(initialValue: value)
        _day = State(initialValue: Self.dayFormatter.date(from: value) ?? .now)
    }

    private var memory: CompanionMemory? {
        let text = kind == .date ? Self.dayFormatter.string(from: day) : value
        return CompanionMemory(kind: kind, subject: subject, value: text)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Type", selection: $kind) {
                    ForEach(CompanionMemory.Kind.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                if kind != .fact {
                    TextField("Title", text: $subject)
                }
                if kind == .date {
                    DatePicker("Important date", selection: $day, displayedComponents: .date)
                } else {
                    TextField("Something they should remember", text: $value, axis: .vertical)
                        .lineLimit(2...6)
                }
            }
            .scrollContentBackground(.hidden)
            .background(VeloraRedesign.ambientBackground)
            .navigationTitle(Text(kind.label))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let memory else { return }
                        onSave(memory.storedText)
                        dismiss()
                    }
                    .disabled(memory == nil)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }
}

/// Notifications is a first-level Me entry (owner 2026-12-25), separate
/// from the account settings list: the system notification switch plus
/// the single "she messages you first" account switch. No rhythm/style
/// choices — one switch, backed by GET/PUT /v2/me/proactive.
private struct NotificationsScreen: View {
    let onBack: () -> Void

    @State private var auth = AppleAuthManager.shared
    @State private var proactive = ProactivePreferencesStore.shared
    /// nil while the permission status is still loading.
    @State private var notificationsEnabled: Bool?
    @State private var notifDenied = false
    @State private var pushMasterOn: Bool = PushMasterSwitch.isOn
    @State private var isUpdatingNotifications = false
    /// nil while the server value is still loading (or unavailable).
    @State private var sheMessagesFirst: Bool?
    @State private var isSavingSheMessagesFirst = false
    @State private var sheMessagesFirstError: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                FigmaBackHeader(
                    title: "Notifications",
                    subtitle: "Alerts and her reaching out first.",
                    systemImage: "bell.fill",
                    onBack: onBack
                )
                // System notifications: asks for permission in-app when it
                // was never requested; once denied, iOS only allows
                // changing it in system settings, so the row jumps there.
                if notifDenied {
                    accountRow(icon: "bell.fill", tile: VeloraPalette.orange, title: "Notifications",
                               value: String(localized: "Off"), action: openSystemSettings)
                } else {
                    notificationToggleRow
                }
                sheMessagesFirstRow
                if let sheMessagesFirstError {
                    Text(sheMessagesFirstError)
                        .font(.system(size: 12))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .task {
            await refreshNotificationStatus()
            await proactive.refresh()
            await loadSheMessagesFirst()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshNotificationStatus() } }
        }
        .onChange(of: auth.isLoggedIn) { _, _ in
            Task { await loadSheMessagesFirst() }
        }
    }

    // MARK: - She messages you first (single switch)

    private var sheMessagesFirstRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "heart.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(VeloraPalette.primary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("She messages you first")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(auth.isLoggedIn
                    ? String(localized: "Companions you chat with can reach out on their own.")
                    : String(localized: "Sign in to change this."))
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted)
            }
            Spacer()
            if sheMessagesFirst == nil && auth.isLoggedIn && sheMessagesFirstError == nil {
                ProgressView()
            } else if sheMessagesFirst == nil && auth.isLoggedIn {
                Button("Retry") { Task { await loadSheMessagesFirst() } }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeloraPalette.primary)
            } else {
                Toggle("", isOn: sheMessagesFirstBinding)
                    .labelsHidden()
                    .tint(VeloraPalette.primary)
                    .disabled(!auth.isLoggedIn || isSavingSheMessagesFirst || sheMessagesFirst == nil)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 16)
    }

    private var sheMessagesFirstBinding: Binding<Bool> {
        Binding(
            get: { sheMessagesFirst ?? false },
            set: { saveSheMessagesFirst($0) }
        )
    }

    private func loadSheMessagesFirst() async {
        guard auth.isLoggedIn, let account = BackendAuth.sessionUserID else {
            sheMessagesFirst = nil
            sheMessagesFirstError = nil
            return
        }
        do {
            let enabled = try await ProactiveService().meProactiveEnabled(expectedAccount: account)
            guard account == BackendAuth.sessionUserID else { return }
            sheMessagesFirst = enabled
            sheMessagesFirstError = nil
        } catch {
            guard account == BackendAuth.sessionUserID else { return }
            // Offline / server unavailable: keep the switch disabled with
            // a plain hint instead of guessing a state.
            sheMessagesFirst = nil
            sheMessagesFirstError = String(localized: "Couldn't load this setting. Check your connection and try again.")
        }
    }

    private func saveSheMessagesFirst(_ on: Bool) {
        guard auth.isLoggedIn, let account = BackendAuth.sessionUserID,
              let previous = sheMessagesFirst, !isSavingSheMessagesFirst else { return }
        sheMessagesFirst = on
        isSavingSheMessagesFirst = true
        sheMessagesFirstError = nil
        Task {
            defer { isSavingSheMessagesFirst = false }
            do {
                let saved = try await ProactiveService().setMeProactiveEnabled(on, expectedAccount: account)
                guard account == BackendAuth.sessionUserID else { return }
                sheMessagesFirst = saved
            } catch {
                guard account == BackendAuth.sessionUserID else { return }
                // Roll back to the last server-confirmed value.
                sheMessagesFirst = previous
                sheMessagesFirstError = String(localized: "Couldn't save. Check your connection and try again.")
            }
        }
    }

    // MARK: - System notifications

    /// Native toggle (owner request 2026-07-17): ON asks permission /
    /// re-registers; OFF genuinely stops pushes by unregistering the
    /// device. Only the "user previously denied in iOS" case must still
    /// route through system settings — Apple offers no API for that.
    private var notificationToggleRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(VeloraPalette.orange, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text("Notifications")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
            Spacer()
            Toggle("", isOn: notificationsToggleBinding)
                .labelsHidden()
                .disabled(isUpdatingNotifications)
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 16)
    }

    private var notificationsToggleBinding: Binding<Bool> {
        Binding(
            get: { (notificationsEnabled ?? false) && pushMasterOn && proactive.preferences?.notificationsMuted != true },
            set: { handleNotificationsToggle($0) }
        )
    }

    private func handleNotificationsToggle(_ on: Bool) {
        let account = BackendAuth.sessionUserID
        guard !isUpdatingNotifications else { return }
        isUpdatingNotifications = true
        pushMasterOn = on
        PushMasterSwitch.isOn = on
        if !on { UIApplication.shared.unregisterForRemoteNotifications() }
        Task {
            defer { isUpdatingNotifications = false }
            await PushNotificationManager.shared.setPushMuted(!on, expectedAccount: account)
            if on { await PushNotificationManager.shared.prepareRemoteNotifications(requestPermission: true) }
            await refreshNotificationStatus()
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsEnabled = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral
        notifDenied = settings.authorizationStatus == .denied
        proactive.updatePermission(settings.authorizationStatus)
    }

    private func accountRow(icon: String, tile: Color, title: LocalizedStringKey, value: String, action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Text(value)
                    .font(.system(size: 12))
                    .foregroundStyle(VeloraPalette.muted)
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VeloraPalette.muted)
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
            .padding(.horizontal, 16)
        }
        .buttonStyle(VeloraPressButtonStyle())
        .disabled(action == nil)
    }
}

private struct ProactiveIntroduction: View {
    let companionID: String
    @State private var dismissed = false

    var body: some View {
        if !dismissed {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Companions you chat with can message you first. Turn this off in Notifications or on a companion’s profile.")
                    ProactiveAlertOptIn(companionID: companionID)
                }
                Spacer(minLength: 4)
                Button { dismissed = true } label: {
                    Image(systemName: "xmark").frame(width: 32, height: 32)
                }
                .accessibilityLabel(Text("Close"))
            }
            .font(.system(size: 12))
            .foregroundStyle(VeloraRedesign.text)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(VeloraRedesign.background.opacity(0.90))
        }
    }
}

private struct ProactiveAlertOptIn: View {
    let companionID: String
    @State private var store = ProactivePreferencesStore.shared

    var body: some View {
        if store.preferences?.canOfferMobileAlerts(for: companionID) == true, PushMasterSwitch.isOn {
            Button("Enable phone alerts") {
                guard let account = store.account else { return }
                Task {
                    guard await store.save(.setMobileAlerts(true), expectedAccount: account),
                          account == BackendAuth.sessionUserID,
                          store.preferences?.mobileAlertsEnabled == true else { return }
                    await PushNotificationManager.shared.prepareRemoteNotifications(requestPermission: true)
                }
            }
            .disabled(store.isSaving)
            .foregroundStyle(VeloraPalette.primary)
        }
        ProactiveDeliveryStatus(showSuccess: false)
    }
}

private struct ProactiveDeliveryStatus: View {
    let showSuccess: Bool
    @State private var proactive = ProactivePreferencesStore.shared
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if proactive.hasError {
                Text("Couldn't update proactive messages. Try again in Notifications.")
            } else if proactive.isSaving {
                ProgressView()
            } else if let preferences = proactive.preferences,
                      preferences.supportsMultipleCompanions ? preferences.mobileAlertsEnabled : preferences.status == .enabled {
                if !PushMasterSwitch.isOn || preferences.notificationsMuted {
                    Text("Saved. Notifications are off in Velora.")
                } else if proactive.authorizationStatus == .denied {
                    Text("Saved. Allow notifications in iOS Settings to get alerts.")
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                } else if proactive.authorizationStatus == .notDetermined {
                    Text("Saved. Notification permission is needed to get alerts.")
                    Button("Allow Notifications") {
                        Task { await PushNotificationManager.shared.prepareRemoteNotifications(requestPermission: true) }
                    }
                } else if !proactive.deviceRegistered || !preferences.deviceRegistered {
                    Text("Saved. This device is still waiting for notification registration.")
                    Button("Retry registration") {
                        Task {
                            await proactive.refresh()
                            await PushNotificationManager.shared.prepareRemoteNotifications()
                        }
                    }
                } else if showSuccess {
                    Text("Proactive messages and notifications are on.")
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(VeloraPalette.muted)
    }
}

/// Account Settings, restored to the original second level (owner
/// 2026-12-25): Language, Notifications switch, proactive messages
/// (single "She messages you first" switch, backend-backed), Content
/// Safety Filters, Restore Purchases. Nothing here belongs on the
/// Me page's first level.
private struct AccountSettingsScreen: View {
    let runtime: VeloraRuntimeState
    let onBack: () -> Void

    @State private var auth = AppleAuthManager.shared
    @State private var proactive = ProactivePreferencesStore.shared
    @State private var notificationsEnabled: Bool?
    @State private var notifDenied = false
    @State private var pushMasterOn: Bool = PushMasterSwitch.isOn
    @State private var isUpdatingNotifications = false
    @State private var sheMessagesFirst: Bool?
    @State private var isSavingSheMessagesFirst = false
    @State private var sheMessagesFirstError: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                FigmaBackHeader(
                    title: "Account Settings",
                    subtitle: "Language, alerts and purchases",
                    systemImage: "gearshape.fill",
                    onBack: onBack
                )
                actionRow(icon: "globe", tile: VeloraPalette.green, title: "Language") {
                    openSystemSettings()
                }
                if notifDenied {
                    infoRow(icon: "bell.fill", tile: VeloraPalette.orange, title: "Notifications",
                            value: String(localized: "Off"), action: openSystemSettings)
                } else {
                    notificationToggleRow
                }
                sheMessagesFirstRow
                if let sheMessagesFirstError {
                    Text(sheMessagesFirstError)
                        .font(.system(size: 12))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                infoRow(icon: "eye.slash.fill", tile: VeloraPalette.emerald,
                        title: "Content Safety Filters", value: String(localized: "Active"), action: nil)
                actionRow(icon: "arrow.clockwise", tile: VeloraPalette.cyan,
                          title: runtime.isPurchasing ? "Restoring..." : "Restore Purchases") {
                    Task { await runtime.restorePurchases() }
                }
                if let status = runtime.statusMessage {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .task {
            await refreshNotificationStatus()
            await proactive.refresh()
            await loadSheMessagesFirst()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshNotificationStatus() } }
        }
        .onChange(of: auth.isLoggedIn) { _, _ in
            Task { await loadSheMessagesFirst() }
        }
    }

    // MARK: - She messages you first (single switch, backend-backed)

    private var sheMessagesFirstRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "heart.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(VeloraPalette.primary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("She messages you first")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(auth.isLoggedIn
                    ? String(localized: "Companions you chat with can reach out on their own.")
                    : String(localized: "Sign in to change this."))
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted)
            }
            Spacer()
            if sheMessagesFirst == nil && auth.isLoggedIn && sheMessagesFirstError == nil {
                ProgressView()
            } else if sheMessagesFirst == nil && auth.isLoggedIn {
                Button("Retry") { Task { await loadSheMessagesFirst() } }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeloraPalette.primary)
            } else {
                Toggle("", isOn: sheMessagesFirstBinding)
                    .labelsHidden()
                    .tint(VeloraPalette.primary)
                    .disabled(!auth.isLoggedIn || isSavingSheMessagesFirst || sheMessagesFirst == nil)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 16)
    }

    private var sheMessagesFirstBinding: Binding<Bool> {
        Binding(
            get: { sheMessagesFirst ?? false },
            set: { saveSheMessagesFirst($0) }
        )
    }

    private func loadSheMessagesFirst() async {
        guard auth.isLoggedIn, let account = BackendAuth.sessionUserID else {
            sheMessagesFirst = nil
            sheMessagesFirstError = nil
            return
        }
        do {
            let enabled = try await ProactiveService().meProactiveEnabled(expectedAccount: account)
            guard account == BackendAuth.sessionUserID else { return }
            sheMessagesFirst = enabled
            sheMessagesFirstError = nil
        } catch {
            guard account == BackendAuth.sessionUserID else { return }
            sheMessagesFirst = nil
            sheMessagesFirstError = String(localized: "Couldn't load this setting. Check your connection and try again.")
        }
    }

    private func saveSheMessagesFirst(_ on: Bool) {
        guard auth.isLoggedIn, let account = BackendAuth.sessionUserID,
              let previous = sheMessagesFirst, !isSavingSheMessagesFirst else { return }
        sheMessagesFirst = on
        isSavingSheMessagesFirst = true
        sheMessagesFirstError = nil
        Task {
            defer { isSavingSheMessagesFirst = false }
            do {
                let saved = try await ProactiveService().setMeProactiveEnabled(on, expectedAccount: account)
                guard account == BackendAuth.sessionUserID else { return }
                sheMessagesFirst = saved
            } catch {
                guard account == BackendAuth.sessionUserID else { return }
                sheMessagesFirst = previous
                sheMessagesFirstError = String(localized: "Couldn't save. Check your connection and try again.")
            }
        }
    }

    // MARK: - System notifications

    private var notificationToggleRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(VeloraPalette.orange, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text("Notifications")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
            Spacer()
            Toggle("", isOn: notificationsToggleBinding)
                .labelsHidden()
                .disabled(isUpdatingNotifications)
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 16)
    }

    private var notificationsToggleBinding: Binding<Bool> {
        Binding(
            get: { (notificationsEnabled ?? false) && pushMasterOn && proactive.preferences?.notificationsMuted != true },
            set: { handleNotificationsToggle($0) }
        )
    }

    private func handleNotificationsToggle(_ on: Bool) {
        let account = BackendAuth.sessionUserID
        guard !isUpdatingNotifications else { return }
        isUpdatingNotifications = true
        pushMasterOn = on
        PushMasterSwitch.isOn = on
        if !on { UIApplication.shared.unregisterForRemoteNotifications() }
        Task {
            defer { isUpdatingNotifications = false }
            await PushNotificationManager.shared.setPushMuted(!on, expectedAccount: account)
            if on { await PushNotificationManager.shared.prepareRemoteNotifications(requestPermission: true) }
            await refreshNotificationStatus()
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsEnabled = settings.authorizationStatus == .authorized
            || settings.authorizationStatus == .provisional || settings.authorizationStatus == .ephemeral
        notifDenied = settings.authorizationStatus == .denied
        proactive.updatePermission(settings.authorizationStatus)
    }

    private func infoRow(icon: String, tile: Color, title: LocalizedStringKey, value: String,
                         action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Text(value)
                    .font(.system(size: 12))
                    .foregroundStyle(VeloraPalette.muted)
                if action != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VeloraPalette.muted)
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
    }

    private func actionRow(icon: String, tile: Color, title: LocalizedStringKey,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeloraPalette.muted)
            }
            .padding(14)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
    }
}

/// Dedicated account identity page (owner request 2026-07-17): the Settings
/// identity card lands here — name, ID, sign-out, and account deletion.
private struct ProfileScreen: View {
    let runtime: VeloraRuntimeState
    let onBack: () -> Void

    @State private var auth = AppleAuthManager.shared
    @State private var showDeleteAccountAlert = false
    @State private var deletionTarget: AccountDeletionTarget?
    @State private var isDeletingAccount = false
    @State private var showNameAlert = false
    @State private var nameDraft = ""
    @State private var avatarImage: UIImage?
    @State private var selectedAvatarPhoto: PhotosPickerItem?
    @Environment(\.modelContext) private var modelContext

    private var shortUserId: String {
        "ID " + String(PushNotificationManager.userId.filter { $0 != "-" }.uppercased().prefix(8))
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 14) {
                FigmaBackHeader(
                    title: "Profile",
                    subtitle: "Your Velora account",
                    systemImage: "person.fill",
                    onBack: onBack
                )

                VStack(spacing: 10) {
                    PhotosPicker(selection: $selectedAvatarPhoto, matching: .images) {
                        ZStack {
                            Circle().fill(VeloraPalette.premiumGradient)
                            if let avatarImage {
                                Image(uiImage: avatarImage)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "person.fill")
                                    .font(.system(size: 34, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 84, height: 84)
                        .clipShape(Circle())
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(VeloraPalette.primary, in: Circle())
                                .allowsHitTesting(false)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Change profile photo")
                    Button {
                        nameDraft = auth.displayName ?? ""
                        showNameAlert = true
                    } label: {
                        HStack(spacing: 7) {
                            Text(auth.displayLabel.isEmpty ? shortUserId : auth.displayLabel)
                                .font(.system(size: 21, weight: .bold, design: .serif))
                                .foregroundStyle(.white)
                            Image(systemName: "pencil")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .buttonStyle(.plain)
                    .alert("Your Name", isPresented: $showNameAlert) {
                        TextField("Display name", text: $nameDraft)
                        Button("Save") { auth.updateDisplayName(nameDraft) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Shown on your profile and to companions.")
                    }
                    if let memberSince = auth.memberSince {
                        Text("Member since \(memberSince.formatted(.dateTime.month(.wide).year()))")
                            .font(.system(size: 12))
                            .foregroundStyle(VeloraPalette.muted)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 10)

                infoRow(icon: "number", tile: Color(hex: 0x4a8df8), title: "User ID", value: shortUserId)
                if let email = auth.email, !email.isEmpty {
                    infoRow(icon: "envelope.fill", tile: VeloraPalette.green, title: "Email", value: email)
                }
                infoRow(icon: "applelogo", tile: Color(hex: 0x8a8a9a), title: "Sign-in Method", value: "Apple")

                actionRow(icon: "rectangle.portrait.and.arrow.right", tile: Color(hex: 0x8a8a9a),
                          title: "Sign Out") {
                    auth.signOut()
                    runtime.statusMessage = String(localized: "Signed out.")
                    onBack()
                }
                // App Store Guideline 5.1.1(v): apps with account sign-in
                // must offer in-app account deletion.
                actionRow(icon: "person.crop.circle.badge.xmark", tile: VeloraPalette.destructive,
                          title: isDeletingAccount ? "Deleting…" : "Delete Account") {
                    guard let target = AccountDeletionTarget.current else {
                        runtime.statusMessage = String(localized: "Sign in with Apple to manage your account.")
                        return
                    }
                    deletionTarget = target
                    showDeleteAccountAlert = true
                }
                .disabled(isDeletingAccount)

                if let status = runtime.statusMessage {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            }
            .padding(.bottom, 32)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .onAppear { loadSavedAvatar() }
        .onChange(of: selectedAvatarPhoto) { _, newItem in
            Task { await applySelectedAvatar(newItem) }
        }
        .alert("Delete your account?", isPresented: $showDeleteAccountAlert) {
            Button("Delete Account", role: .destructive) {
                guard let target = deletionTarget else { return }
                Task { await deleteAccount(target) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes your account, characters, chats, and memories. Velora may retain limited App Store transaction and promotion records as described in the Privacy Policy. Cancel active subscriptions separately in App Store settings.")
        }
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func loadSavedAvatar() {
        guard avatarImage == nil,
              let avatarID = AccountLocalCache.profileAvatarID() else { return }
        let url = CompanionAvatarStore().fileURL(for: "\(avatarID).jpg")
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return }
            await MainActor.run { avatarImage = image }
        }
    }

    @MainActor
    private func applySelectedAvatar(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        let account = AccountLocalCache.accountID
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data),
              AccountLocalCache.isStillCurrent(account) else { return }
        let jpegData = image.jpegData(compressionQuality: 0.88) ?? data
        if let avatarID = AccountLocalCache.profileAvatarID() {
            _ = try? CompanionAvatarStore().saveAvatarData(jpegData, id: avatarID)
        }
        avatarImage = image
        // Signed out the avatar is device-local (guest-local file,
        // merged at sign-in). Signed in, upload + record the URL
        // against the account so a reinstall can restore it.
        guard let account else { return }
        Task {
            let service = ProactiveService()
            do {
                let url = try await service.uploadAvatar(imageB64: jpegData.base64EncodedString())
                guard AccountLocalCache.isStillCurrent(account) else { return }
                try await service.setProfileAvatar(
                    userId: account,
                    avatarURL: url
                )
            } catch {
                print("[Profile] profile avatar upload failed: \(error)")
            }
        }
    }

    @MainActor
    private func deleteAccount(_ target: AccountDeletionTarget) async {
        guard !isDeletingAccount, AccountDeletionTarget.current == target else { return }
        isDeletingAccount = true
        defer { isDeletingAccount = false }
        let account = target.userID
        // Capture this account's local artefacts before the server call so
        // they can be wiped afterwards; nothing of another account that
        // shares this device may be touched.
        let profileStore = AccountLocalCache.profileStore()
        let ownedProfiles = (try? profileStore.loadUserCreatedProfiles()) ?? []
        let ownedOverrides = Array(OfficialOverrideStore.overrides().values)
        let ownsLegacy = AccountLocalCache.ownsLegacyData
        let profileAvatarID = AccountLocalCache.profileAvatarID()
        do {
            try await ProactiveService().deleteAccount(target)
        } catch {
            guard AccountDeletionTarget.current == target else { return }
            runtime.statusMessage = String(localized: "Account deletion failed: \(error.localizedDescription)")
            return
        }
        // Clean only the captured account's storage, even if the user has
        // signed into a different account while the request was in flight.
        // A fresh session with the same ID owns the namespace now.
        if BackendAuth.sessionUserID == account, AccountDeletionTarget.current != target { return }
        do {
            AccountLocalCache.purgeDefaults(account: account)
            profileStore.removeAll()
            ProactivePreferencesStore.shared.purge(account: account)
            AppEntitlements.shared.purgeDeferredSyncs(for: account)

            let avatarStore = CompanionAvatarStore()
            for profile in ownedProfiles + ownedOverrides {
                avatarStore.deleteAvatar(profile.avatarSource)
            }
            if let profileAvatarID {
                try? FileManager.default.removeItem(
                    at: avatarStore.fileURL(for: "\(profileAvatarID).jpg")
                )
            }
            if ownsLegacy {
                try? FileManager.default.removeItem(
                    at: avatarStore.fileURL(for: "me_avatar.jpg")
                )
            }

            let memoryPrefix = "velora.account.\(account).companion."
            let memories = (try? modelContext.fetch(FetchDescriptor<StoredMemoryItem>())) ?? []
            for item in memories
            where item.namespace.hasPrefix(memoryPrefix)
                || (ownsLegacy && item.namespace.hasPrefix("velora.companion.")) {
                modelContext.delete(item)
            }
            let images = (try? modelContext.fetch(FetchDescriptor<ImageGenerationRecord>())) ?? []
            for record in images where record.accountID == account || (ownsLegacy && record.accountID.isEmpty) {
                modelContext.delete(record)
            }
            let videos = (try? modelContext.fetch(FetchDescriptor<VideoGenerationRecord>())) ?? []
            for record in videos where record.accountID == account || (ownsLegacy && record.accountID.isEmpty) {
                if let path = record.localCachePath {
                    try? FileManager.default.removeItem(atPath: path)
                }
                modelContext.delete(record)
            }
            try? modelContext.save()
        }
        guard auth.finishAccountDeletion(target) else { return }
        CompanionNicknameStore.shared.reloadForCurrentAccount()
        runtime.reloadSavedCompanionIDs()
        runtime.statusMessage = String(localized: "Your account and data have been deleted.")
        onBack()
    }

    private func infoRow(icon: String, tile: Color, title: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
            Spacer()
            Text(value)
                .font(.system(size: 12))
                .foregroundStyle(VeloraPalette.muted)
        }
        .padding(14)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 16)
    }

    private func actionRow(icon: String, tile: Color, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeloraPalette.muted)
            }
            .padding(14)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08)))
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
    }
}

private struct FigmaBackHeader: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemImage: String
    let onBack: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VeloraBackButton(action: onBack)
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(VeloraRedesign.ctaText)
                .frame(width: 38, height: 38)
                .background(VeloraPalette.primaryGradient, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 20, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(VeloraPalette.muted)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        // Transparent: the ambient background behind shows through, so
        // the header never reads as a black/grey band. (It used to paint
        // opaque grey 0x1c1c1f at 95% — the reported black top bar.)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
        }
    }
}

/// The Me gold card is the subscription purchase entry (paywall);
/// subscription status lives in the My Subscription menu row below.
private struct MeProCard: View {
    let runtime: VeloraRuntimeState
    let onNavigate: (VeloraScreen) -> Void

    @State private var selectedYearly = true

    /// Draft gold (150deg): #FFF3D6, #F2CF92 34%, #DFA94F 62%,
    /// #C98D33 85%, #EEC27E.
    private static let goldGradient = LinearGradient(
        stops: [
            .init(color: Color(hex: 0xFFF3D6), location: 0.0),
            .init(color: Color(hex: 0xF2CF92), location: 0.34),
            .init(color: Color(hex: 0xDFA94F), location: 0.62),
            .init(color: Color(hex: 0xC98D33), location: 0.85),
            .init(color: Color(hex: 0xEEC27E), location: 1.0)
        ],
        startPoint: UnitPoint(x: 0.2, y: 0.0), endPoint: UnitPoint(x: 0.8, y: 1.0)
    )

    /// Diagonal sheen (115deg): transparent 30%, white .55 at 46%,
    /// transparent 60%.
    private static let sheenGradient = LinearGradient(
        stops: [
            .init(color: .clear, location: 0.30),
            .init(color: .white.opacity(0.55), location: 0.46),
            .init(color: .clear, location: 0.60)
        ],
        startPoint: UnitPoint(x: 0.15, y: 0.0), endPoint: UnitPoint(x: 0.85, y: 1.0)
    )

    /// Top gloss (inset 0 2px 0 white .95, softened into a short fade)
    /// and bottom inner shade (inset 0 -4px 10px dark gold .45).
    private static let cardTopGloss = LinearGradient(
        stops: [
            .init(color: .white.opacity(0.55), location: 0.0),
            .init(color: .clear, location: 0.35)
        ],
        startPoint: .top, endPoint: .bottom
    )
    private static let cardBottomShade = LinearGradient(
        stops: [
            .init(color: .clear, location: 0.65),
            .init(color: Color(hex: 0x82550F).opacity(0.45), location: 1.0)
        ],
        startPoint: .top, endPoint: .bottom
    )

    private var monthlyPrice: String {
        runtime.displayPrice(for: IAPProductCatalog.proMonthly) ?? "—"
    }

    private var yearlyPrice: String {
        runtime.displayPrice(for: IAPProductCatalog.proYearly) ?? "—"
    }

    var body: some View {
        Button { onNavigate(.paywall) } label: {
            cardContent
                .padding(EdgeInsets(top: 18, leading: 20, bottom: 16, trailing: 20))
                .background { goldPanel }
                .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .buttonStyle(VeloraPressButtonStyle())
        .shadow(color: Color(hex: 0xC98D33).opacity(0.42), radius: 54, x: 0, y: 30)
        .accessibilityHint("Opens Velora Pro")
    }

    /// Yearly saving vs paying monthly for a year, from real StoreKit
    /// prices. Nil when prices have not loaded or yearly is not cheaper,
    /// so the badge never states a figure we cannot back.
    private var yearlySavePercent: Int? {
        guard let monthly = runtime.priceValue(for: IAPProductCatalog.proMonthly),
              let yearly = runtime.priceValue(for: IAPProductCatalog.proYearly),
              monthly > 0 else { return nil }
        let fullYear = monthly * 12
        guard yearly < fullYear else { return nil }
        let percent = (1 - yearly / fullYear) * 100
        return Int(NSDecimalNumber(decimal: percent).doubleValue.rounded())
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x3D2708))
                    .padding(.top, 5)
                    .accessibilityHidden(true)
                Text("VELORA PRO")
                    .font(VeloraRedesign.display(28, .semibold))
                    .tracking(3.4)
                    .foregroundStyle(Color(hex: 0x3D2708))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Spacer(minLength: 0)
                Image(systemName: "crown")
                    .font(.system(size: 46, weight: .thin))
                    .foregroundStyle(Color(hex: 0x8A5E14).opacity(0.55))
                    .rotationEffect(.degrees(6))
                    .accessibilityHidden(true)
            }
            if runtime.tier == .pro && !runtime.isTrialPro {
                Text(runtime.planBadgeText)
                    .font(VeloraRedesign.sans(14, .bold))
                    .foregroundStyle(Color(hex: 0x5C3D10))
                    .padding(.top, 9)
            } else {
                // Two deliberate lines so the full slogan always shows
                // on the gold card instead of truncating to one line.
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unlock her bolder, more intimate side.")
                    Text("She takes the lead with Pro.")
                }
                .font(VeloraRedesign.sans(13.5, .semibold))
                .foregroundStyle(Color(hex: 0x5C3D10))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
                HStack(spacing: 0) {
                    priceOption(price: monthlyPrice, note: "per month", isYearly: false)
                    priceOption(price: yearlyPrice, note: "per year", isYearly: true)
                }
                .padding(.top, 14)
            }
        }
    }

    private var goldPanel: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return ZStack {
            shape.fill(Self.goldGradient)
            shape.fill(Self.cardTopGloss)
            shape.fill(Self.cardBottomShade)
            shape.fill(Self.sheenGradient)
            // Draft `inset 0 2px 0 rgba(255,255,255,.95)`: solid 2pt top
            // highlight (SwiftUI has no inset box-shadow; a short solid
            // line across the top is the closest native shape).
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(.white.opacity(0.95))
                .frame(height: 2)
                .padding(.horizontal, 30)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 1)
        }
    }

    private func priceOption(price: String, note: String, isYearly: Bool) -> some View {
        let isSelected = selectedYearly == isYearly
        // Nested-button fix (fix 2026-12-10 #9): the inner price button
        // used to swallow the tap (select only, never navigated). Now a
        // price tap selects that plan, hands it to the paywall, and opens
        // the subscription page — tap price = select + navigate. The
        // outer card button does not fire for taps on the price
        // (innermost button wins), so there is no double navigation.
        return Button {
            selectedYearly = isYearly
            PaywallPlanHandoff.initialSelectedPlan = isYearly ? 0 : 1
            onNavigate(.paywall)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(price)
                    .font(VeloraRedesign.display(26, .semibold))
                    .foregroundStyle(Color(hex: 0x3D2708))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(note)
                    .font(VeloraRedesign.sans(12, .medium))
                    .foregroundStyle(Color(hex: 0x6D4A14))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .background {
                // Owner reference: monthly sits on a pale block, yearly
                // sits directly on the gold with the save badge above it.
                if !isYearly {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: [.white.opacity(0.62), .white.opacity(0.28)],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(
                                isSelected ? Color(hex: 0x7A5210) : Color.white.opacity(0.75),
                                lineWidth: isSelected ? 2.5 : 1
                            )
                        )
                } else if isSelected {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(hex: 0x7A5210), lineWidth: 2.5)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isYearly, let percent = yearlySavePercent, percent > 0 {
                    Text(String(format: String(localized: "Save %lld%%"), percent))
                        .font(VeloraRedesign.sans(11, .bold))
                        .foregroundStyle(Color(hex: 0xF3D9A4))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.88), in: Capsule())
                        .offset(x: -6, y: -11)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
    }
}

private struct MeScreen: View {
    let runtime: VeloraRuntimeState
    let companions: [CompanionProfile]
    let index: ConversationIndex
    let unreadCount: Int
    let onNavigate: (VeloraScreen) -> Void
    let onSelectCompanion: (CompanionProfile) -> Void

    @State private var auth = AppleAuthManager.shared
    @State private var proactive = ProactivePreferencesStore.shared
    @State private var avatarImage: UIImage?


    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                accountHeader
                MeProCard(runtime: runtime, onNavigate: onNavigate)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                meMenuList
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
                if let status = runtime.statusMessage {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 14)
                }
                clusters
                favoritesSection
            }
            .padding(.bottom, 100)
        }
        .background {
            ZStack {
                VeloraRedesign.ambientBackground
                VeloraRedesign.ambientTopGlow
                VeloraRedesign.ambientMidGlow
            }
            .ignoresSafeArea()
        }
        .onAppear {
            loadSavedAvatar()
        }
        .task {
            await proactive.refresh()
        }
        .onChange(of: proactive.account) { _, _ in
            avatarImage = nil
            loadSavedAvatar()
        }
        .onChange(of: auth.isLoggedIn) { _, _ in
            avatarImage = nil
            loadSavedAvatar()
        }
    }

    private func loadSavedAvatar() {
        guard avatarImage == nil,
              let avatarID = AccountLocalCache.profileAvatarID() else { return }
        let url = CompanionAvatarStore().fileURL(for: "\(avatarID).jpg")
        // File read + decode off the main thread: this runs on the tab
        // switch frame and used to block it synchronously.
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return }
            await MainActor.run { avatarImage = image }
        }
    }

    // MARK: - Derived data

    private var conversationCount: Int {
        companions.filter { index.previews[$0.id] != nil }.count
    }

    private var createdCount: Int {
        companions.filter { $0.isUserCreated }.count
    }

    private var savedCount: Int {
        runtime.savedCompanions(from: companions).count
    }

    /// Stable per-device handle shown before the user ever signs in — never a bare "Guest".
    private var anonymousHandle: String {
        let digits = PushNotificationManager.userId.filter { $0 != "-" }.uppercased()
        return "ID " + String(digits.prefix(8))
    }

    // MARK: - Account header

    /// Top identity row: circular avatar, name, plan line, and Edit
    /// Profile. The old top-right gear is gone; Account Settings stays
    /// in the menu below. Signed out, Apple sign-in sits under the row.
    @ViewBuilder
    private var accountHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button {
                    if auth.isLoggedIn { onNavigate(.profile) }
                } label: {
                    accountAvatar
                }
                .buttonStyle(.plain)
                .disabled(!auth.isLoggedIn)
                .accessibilityLabel("Profile")
                VStack(alignment: .leading, spacing: 4) {
                    Text(auth.isLoggedIn
                        ? (auth.displayLabel.isEmpty ? anonymousHandle : auth.displayLabel)
                        : String(localized: "Not signed in"))
                        .font(VeloraRedesign.display(28, .semibold))
                        .foregroundStyle(VeloraRedesign.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.64)
                    Text(planLine)
                        .font(VeloraRedesign.sans(13, .medium))
                        .foregroundStyle(VeloraRedesign.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 8)
                if auth.isLoggedIn {
                    Button { onNavigate(.profile) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Edit Profile")
                                .font(VeloraRedesign.sans(13, .semibold))
                        }
                        .foregroundStyle(VeloraRedesign.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.06), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            if !auth.isLoggedIn {
                SignInWithAppleButton(.signIn,
                    onRequest: { $0.requestedScopes = [.fullName, .email] },
                    onCompletion: { auth.handleAuthorization($0) }
                )
                .signInWithAppleButtonStyle(.whiteOutline)
                .frame(height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .disabled(auth.isSigningIn)
                .opacity(auth.isSigningIn ? 0.6 : 1)
                if auth.isSigningIn {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Signing in…")
                            .font(VeloraRedesign.sans(13, .medium))
                            .foregroundStyle(VeloraRedesign.textMuted)
                    }
                }
                if let signInError = auth.signInErrorMessage {
                    Text(signInError)
                        .font(VeloraRedesign.sans(13, .medium))
                        .foregroundStyle(.red)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 16)
    }

    private var planLine: String {
        if runtime.tier == .pro {
            return String(localized: "Pro plan")
        }
        return String(localized: "Free plan · 10–15 min a day")
    }

    private var accountAvatar: some View {
        ZStack {
            VeloraRedesign.card
            if let avatarImage {
                Image(uiImage: avatarImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person")
                    .font(.system(size: 28))
                    .foregroundStyle(VeloraRedesign.textMuted)
            }
        }
        .frame(width: 72, height: 72)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color(hex: 0xE9C27E).opacity(0.85), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.35), radius: 10, x: 0, y: 6)
        .contentShape(Circle())
    }

    /// First-level menu matching the Me reference: Energy, Notifications,
    /// Account Settings, Profile, Privacy Policy, Terms of Service.
    /// The gold card remains the Pro purchase entry.
    private var meMenuList: some View {
        VStack(spacing: 0) {
            accountMenuRow("Energy", icon: "bolt.fill", tint: Color(hex: 0xF0C98D),
                           value: VeloraRedesign.thousands(runtime.coinBalance)) {
                onNavigate(.creditsStore)
            }
            menuDivider
            accountMenuRow("Notifications", icon: "bell.fill", tint: Color(hex: 0xC9A6F2),
                           value: unreadCount > 0 ? String(localized: "\(unreadCount) new") : nil,
                           highlighted: unreadCount > 0) {
                onNavigate(.notifications)
            }
            menuDivider
            accountMenuRow("Account Settings", icon: "gearshape.fill", tint: Color(hex: 0xC9A6F2),
                           value: proactiveStatusText) {
                onNavigate(.accountSettings)
            }
            menuDivider
            accountMenuRow("Profile", icon: "person.fill", tint: Color(hex: 0xC9A6F2)) {
                if auth.isLoggedIn { onNavigate(.profile) }
            }
            menuDivider
            accountMenuRow("Privacy Policy", icon: "heart", tint: Color(hex: 0xC9A6F2)) {
                openLegalPage("https://www.velora.black/privacy.html")
            }
            menuDivider
            accountMenuRow("Terms of Service", icon: "doc.text.fill", tint: Color(hex: 0xC9A6F2)) {
                openLegalPage("https://www.velora.black/terms.html")
            }
        }
        .veloraGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.32), radius: 36, x: 0, y: 18)
    }

    private var proactiveStatusText: String? {
        guard auth.isLoggedIn, let preferences = proactive.preferences else { return nil }
        return preferences.masterIsOn
            ? String(localized: "Proactive on")
            : String(localized: "Proactive off")
    }

    private func openLegalPage(_ address: String) {
        guard let url = URL(string: address) else { return }
        UIApplication.shared.open(url)
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(VeloraRedesign.border)
            .frame(height: 1)
            .padding(.leading, 60)
            .accessibilityHidden(true)
    }

    private func accountMenuRow(
        _ title: LocalizedStringKey, icon: String, tint: Color, value: String? = nil,
        highlighted: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.06), in: Circle())
                    .overlay(alignment: .topTrailing) {
                        if highlighted {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(hex: 0xFF8FAE), Color(hex: 0xE63E6E)],
                                        startPoint: .top, endPoint: .bottom
                                    )
                                )
                                .frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(VeloraRedesign.background, lineWidth: 2))
                                .shadow(color: Color(hex: 0xE63E6E).opacity(0.55), radius: 8, x: 0, y: 3)
                                .offset(x: 3, y: -3)
                        }
                    }
                    .accessibilityHidden(true)
                Text(title)
                    .font(VeloraRedesign.sans(15, .semibold))
                    .foregroundStyle(VeloraRedesign.text)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if let value {
                    Text(value)
                        .font(VeloraRedesign.sans(14, highlighted ? .bold : .medium))
                        .foregroundStyle(highlighted ? VeloraRedesign.rose : VeloraRedesign.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(VeloraRedesign.textMuted.opacity(0.75))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(VeloraPressButtonStyle())
    }

    // MARK: - Stat clusters

    /// Four shortcut tiles in one row: conversations, energy, creations, favorites.
    private var clusters: some View {
        HStack(spacing: 10) {
            statTile(icon: "bubble.left", value: "\(conversationCount)", label: "Conversations") {
                onNavigate(.chatlist)
            }
            statTile(icon: "bolt.fill", value: VeloraRedesign.thousands(runtime.coinBalance), label: "Energy") {
                onNavigate(.creditsStore)
            }
            statTile(icon: "square.and.pencil", value: "\(createdCount)", label: "Me Created") {
                onNavigate(.myCreations)
            }
            statTile(icon: "bookmark", value: "\(savedCount)", label: "Me Saved") {
                onNavigate(.savedCompanions)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
    }

    private func statTile(icon: String, value: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(VeloraRedesign.textSecondary)
                Text(value)
                    .font(VeloraRedesign.display(22, .semibold))
                    .foregroundStyle(VeloraRedesign.text)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(LocalizedStringKey(label))
                    .font(VeloraRedesign.sans(11, .medium))
                    .foregroundStyle(VeloraRedesign.textMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 4)
            .veloraGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(VeloraPressButtonStyle())
    }

    // MARK: - My Creations

    /// Saved characters as a circular avatar strip, with See all on the right.
    @ViewBuilder
    private var favoritesSection: some View {
        let saved = runtime.savedCompanions(from: companions)
        if !saved.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("My Favorites")
                        .font(VeloraRedesign.sans(16, .semibold))
                        .foregroundStyle(VeloraRedesign.text)
                    Spacer()
                    Button { onNavigate(.savedCompanions) } label: {
                        HStack(spacing: 2) {
                            Text("See all")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .font(VeloraRedesign.sans(13, .medium))
                        .foregroundStyle(VeloraRedesign.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(saved.prefix(6)) { companion in
                            Button {
                                onSelectCompanion(companion)
                                onNavigate(.detail)
                            } label: {
                                CompanionImage(companion: companion)
                                    .frame(width: 58, height: 58)
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
                            }
                            .buttonStyle(VeloraPressButtonStyle())
                            .accessibilityLabel(companion.callName)
                        }
                        if saved.count > 6 {
                            Button { onNavigate(.savedCompanions) } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(VeloraRedesign.textSecondary)
                                    .frame(width: 58, height: 58)
                                    .background(Color.white.opacity(0.06), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("See all")
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.top, 22)
        }
    }

}

private struct CreationCard: View {
    let companion: CompanionProfile

    var body: some View {
        ZStack(alignment: .top) {
            CompanionImage(companion: companion)
            HStack {
                Text(creationCardStateLabel)
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.3)
                    .foregroundStyle(companion.isPubliclyVisible ? VeloraPalette.cyan : Color.white.opacity(0.9))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.60), in: Capsule())
                Spacer()
            }
            .padding(8)
            VStack {
                Spacer()
                Text(companion.callName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .padding(.top, 26)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .background(VeloraPalette.secondary)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(VeloraPalette.border))
    }

    private var creationCardStateLabel: String {
        switch companion.publishState {
        case .privateOnly: return String(localized: "PRIVATE")
        case .pendingReview, .published: return String(localized: "PUBLIC")
        case .rejected: return String(localized: "REJECTED")
        }
    }
}

private struct AddCreationCard: View {
    var body: some View {
        // The dashed shape is the sizing element (same 3:4 footprint as the
        // character cards) with the plus overlaid dead-center — sizing a
        // content VStack made the frame collapse into a short strip.
        RoundedRectangle(cornerRadius: 16)
            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
            .foregroundStyle(.white.opacity(0.18))
            .background(Color.white.opacity(0.02), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("New Companion")
                        .font(.system(size: 11))
                        .foregroundStyle(VeloraPalette.muted)
                }
            )
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
    }
}

// MARK: - Account-scoped local cache

/// Namespaces every piece of private on-device data (chat history, created
/// companions, favourites, nicknames, memories, blocklist, usage counters)
/// by identity. Signed in, the namespace is the real Apple-linked account
/// and follows it across sign-out/sign-in. Signed out, the namespace is
/// the fixed device-local `guest-local` identity (owner decision
/// 2026-12-25): chat, creations, favourites and memories live only on
/// this device, sync nothing to the backend, and merge into the real
/// account at sign-in. Switching identity must never surface another
/// identity's private data.
///
/// Data written before this isolation existed lives under unscoped legacy
/// keys with no recorded owner. The first account to run after the update
/// claims it (same approach as ProactiveSettingsStore's legacy preferences):
/// on a personal device that account is the owner, and claiming moves the
/// data under its namespace so no later account can reach it. Legacy values
/// are only ever read for the claiming account and are removed once a
/// scoped value is written.
enum AccountLocalCache {
    private static let legacyOwnerKey = "velora.localCache.legacyOwner"

    /// Fixed signed-out namespace. Not an account: never sent to the
    /// backend as a user id, never owns a session or a wallet.
    static let guestLocalID = "guest-local"

    /// The real signed-in account, or nil signed out. This is the
    /// server-sync gate: anything that uploads, registers, or spends
    /// Energy requires a non-nil accountID.
    static var accountID: String? {
        let id = BackendAuth.sessionUserID
        return (id?.isEmpty == false) ? id : nil
    }

    static var isGuestLocal: Bool { accountID == nil }

    /// Namespace all local private data reads/writes under right now:
    /// the real account signed in, `guest-local` signed out.
    static var localNamespaceID: String { accountID ?? guestLocalID }

    /// Late-result guard for async work: capture the identity when a
    /// request starts and re-check before writing its result into cache
    /// or UI. A sign-in / sign-out / account switch in between makes
    /// the captured identity stale, and the result must be discarded
    /// instead of landing in the next namespace. A nil capture means
    /// the work started signed out (guest-local).
    static func isStillCurrent(_ capturedAccountID: String?) -> Bool {
        (capturedAccountID ?? guestLocalID) == localNamespaceID
    }

    /// True when the current identity owns the pre-isolation legacy
    /// data, claiming it first if nobody has yet. The claim follows
    /// the data through the guest-local → real-account merge.
    @discardableResult
    static func claimLegacyOwnerIfNeeded() -> Bool {
        let owner = localNamespaceID
        let defaults = UserDefaults.standard
        if defaults.string(forKey: legacyOwnerKey) == nil {
            defaults.set(owner, forKey: legacyOwnerKey)
        }
        return defaults.string(forKey: legacyOwnerKey) == owner
    }

    static var ownsLegacyData: Bool {
        UserDefaults.standard.string(forKey: legacyOwnerKey) == localNamespaceID
    }

    /// "velora.chatHistory.x" -> "velora.account.<id>.chatHistory.x",
    /// where <id> is the real account signed in and `guest-local`
    /// signed out. Always resolvable: local data works in both modes.
    static func scopedKey(forLegacyKey legacyKey: String) -> String? {
        let suffix = legacyKey.hasPrefix("velora.")
            ? String(legacyKey.dropFirst("velora.".count))
            : legacyKey
        return "velora.account.\(localNamespaceID).\(suffix)"
    }

    static func object(forLegacyKey legacyKey: String) -> Any? {
        guard let scoped = scopedKey(forLegacyKey: legacyKey) else { return nil }
        if let value = UserDefaults.standard.object(forKey: scoped) { return value }
        guard claimLegacyOwnerIfNeeded() else { return nil }
        return UserDefaults.standard.object(forKey: legacyKey)
    }

    static func data(forLegacyKey legacyKey: String) -> Data? {
        object(forLegacyKey: legacyKey) as? Data
    }

    static func stringArray(forLegacyKey legacyKey: String) -> [String]? {
        object(forLegacyKey: legacyKey) as? [String]
    }

    static func dictionary(forLegacyKey legacyKey: String) -> [String: Any]? {
        object(forLegacyKey: legacyKey) as? [String: Any]
    }

    static func integer(forLegacyKey legacyKey: String) -> Int {
        (object(forLegacyKey: legacyKey) as? NSNumber)?.intValue ?? 0
    }

    /// Writes under the account namespace and drops the legacy copy (when
    /// this account owns it) so the value exists in exactly one place.
    static func set(_ value: Any?, forLegacyKey legacyKey: String) {
        guard let scoped = scopedKey(forLegacyKey: legacyKey) else { return }
        if let value {
            UserDefaults.standard.set(value, forKey: scoped)
        } else {
            UserDefaults.standard.removeObject(forKey: scoped)
        }
        if ownsLegacyData {
            UserDefaults.standard.removeObject(forKey: legacyKey)
        }
    }

    static func remove(legacyKey: String) {
        set(nil, forLegacyKey: legacyKey)
    }

    /// Created-companion store for the current identity: the real
    /// account signed in, the guest-local file signed out.
    static func profileStore() -> CompanionProfileStore {
        CompanionProfileStore(
            accountID: localNamespaceID,
            migrateLegacy: claimLegacyOwnerIfNeeded()
        )
    }

    /// Memory namespace for a companion under the current identity
    /// (guest-local signed out — memories stay on device until
    /// sign-in merges them). Legacy rows used "velora.companion.<id>";
    /// scoped rows use "velora.account.<id>.companion.<id>" and legacy
    /// rows are rewritten into the claiming identity's namespace.
    static func memoryNamespace(for companion: CompanionProfile) -> String? {
        let suffix = companion.memoryNamespace.hasPrefix("velora.")
            ? String(companion.memoryNamespace.dropFirst("velora.".count))
            : companion.memoryNamespace
        return "velora.account.\(localNamespaceID).\(suffix)"
    }

    static func memoryNamespace(companionID: String) -> String? {
        "velora.account.\(localNamespaceID).companion.\(companionID.lowercased())"
    }

    static var memoryNamespacePrefix: String? {
        "velora.account.\(localNamespaceID).companion."
    }

    /// Profile-avatar file id for the current identity; migrates the
    /// legacy shared "me_avatar.jpg" into the claiming identity's file.
    static func profileAvatarID() -> String? {
        let safe = localNamespaceID.map { character -> Character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
                ? character
                : "_"
        }
        let id = "me_avatar-\(String(safe))"
        let store = CompanionAvatarStore()
        let scopedURL = store.fileURL(for: "\(id).jpg")
        let legacyURL = store.fileURL(for: "me_avatar.jpg")
        if !FileManager.default.fileExists(atPath: scopedURL.path),
           FileManager.default.fileExists(atPath: legacyURL.path),
           claimLegacyOwnerIfNeeded() {
            try? FileManager.default.moveItem(at: legacyURL, to: scopedURL)
        }
        return id
    }

    /// Deletes every private default belonging to `account` (account
    /// deletion), including legacy keys when that account claimed them.
    /// Other accounts' namespaces on the same device are untouched.
    static func purgeDefaults(account: String) {
        let defaults = UserDefaults.standard
        let scopedPrefix = "velora.account.\(account)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(scopedPrefix) {
            defaults.removeObject(forKey: key)
        }
        guard defaults.string(forKey: legacyOwnerKey) == account else { return }
        let legacyPrefixes = [
            "velora.chatHistory.", "velora.conversation.",
            "velora.dailyChat.", "velora.ttsMessages.", "velora.images."
        ]
        let legacyKeys: Set<String> = [
            "velora.savedCompanionIDs", "velora.companionNicknames",
            "velora.officialOverrides", "velora.officialHiddenIds",
            "velora.blockedCreatorIDs", "velora.reportedCompanionIDs",
            "velora.usageReportedCompanionIds",
            "velora.retiredLocalOfficialDuplicates.v1",
            "velora.retiredStaleAvatarOverrides.v2",
            "velora.retiredRenAvatarOverride.v1"
        ]
        for key in defaults.dictionaryRepresentation().keys
        where legacyKeys.contains(key) || legacyPrefixes.contains(where: { key.hasPrefix($0) }) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: legacyOwnerKey)
    }

    /// Identity merge on device: guest-local (or a legacy guest-row
    /// namespace) into the real account at sign-in, or a legacy guest
    /// namespace into guest-local on upgrade. Chat history, created
    /// companions and favorites must follow, or they stay invisible
    /// under the old id while the session sits on the new identity
    /// (owner bug 2026-12-25: energy appeared, creation/favorites/chat
    /// did not). Merges every `velora.account.<from>.*` default into
    /// the target namespace, the created-companion profile file, and
    /// the profile avatar file. The source namespace is removed
    /// afterwards, so re-running the merge is a no-op and guest assets
    /// can never merge twice.
    static func migrateAccountNamespace(from source: String, to target: String) {
        guard source != target, !source.isEmpty, !target.isEmpty else { return }
        let defaults = UserDefaults.standard
        let sourcePrefix = "velora.account.\(source)."
        let targetPrefix = "velora.account.\(target)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(sourcePrefix) {
            let suffix = String(key.dropFirst(sourcePrefix.count))
            let targetKey = targetPrefix + suffix
            guard let incoming = defaults.object(forKey: key) else { continue }
            if suffix.hasSuffix(".confirmedMemories") {
                // Guest sync status never confirms server ownership.
                defaults.removeObject(forKey: key)
                continue
            }
            if let existing = defaults.object(forKey: targetKey) {
                defaults.set(mergedLocalValue(suffix: suffix, existing: existing, incoming: incoming),
                             forKey: targetKey)
            } else {
                defaults.set(incoming, forKey: targetKey)
            }
            defaults.removeObject(forKey: key)
        }
        if defaults.string(forKey: legacyOwnerKey) == source {
            defaults.set(target, forKey: legacyOwnerKey)
        }
        // Created companions live in a per-account profile file.
        let sourceStore = CompanionProfileStore(accountID: source)
        let targetStore = CompanionProfileStore(accountID: target)
        let incomingProfiles = (try? sourceStore.loadUserCreatedProfiles()) ?? []
        if !incomingProfiles.isEmpty {
            var merged = (try? targetStore.loadUserCreatedProfiles()) ?? []
            for profile in incomingProfiles {
                if let index = merged.firstIndex(where: { $0.id == profile.id }) {
                    merged[index] = profile
                } else {
                    merged.append(profile)
                }
            }
            try? targetStore.saveUserCreatedProfiles(merged)
            try? sourceStore.saveUserCreatedProfiles([])
        }
        // Profile avatar file.
        func avatarFileID(_ account: String) -> String {
            let safe = account.map { character -> Character in
                character.isLetter || character.isNumber || character == "-" || character == "_"
                    ? character : "_"
            }
            return "me_avatar-\(String(safe))"
        }
        let avatarStore = CompanionAvatarStore()
        let sourceAvatar = avatarStore.fileURL(for: "\(avatarFileID(source)).jpg")
        let targetAvatar = avatarStore.fileURL(for: "\(avatarFileID(target)).jpg")
        if FileManager.default.fileExists(atPath: sourceAvatar.path),
           !FileManager.default.fileExists(atPath: targetAvatar.path) {
            try? FileManager.default.moveItem(at: sourceAvatar, to: targetAvatar)
        }
    }

    private static func mergedLocalValue(suffix: String, existing: Any, incoming: Any) -> Any {
        if suffix.hasSuffix(".memorySegments") { return existing }
        if suffix.hasSuffix(".contextAfter"), let first = existing as? Date, let second = incoming as? Date {
            return max(first, second)
        }
        if let a = existing as? Data, let b = incoming as? Data,
           let merged = StorySave.merge(suffix: suffix, existing: a, incoming: b) { return merged }
        if suffix.hasPrefix("dailyChat."), let a = existing as? Int, let b = incoming as? Int {
            return max(a, b)
        }
        // Chat history: union both threads, guest (most recent device
        // activity) appended after the real account's older thread.
        if suffix.hasPrefix("chatHistory."),
           let existingData = existing as? Data, let incomingData = incoming as? Data,
           let existingMessages = try? JSONDecoder().decode([FigmaChatMessage].self, from: existingData),
           let incomingMessages = try? JSONDecoder().decode([FigmaChatMessage].self, from: incomingData) {
            var seen: [String: Int] = [:]
            for message in existingMessages {
                seen["\(message.fromUser)|\(message.textContent)", default: 0] += 1
            }
            var merged = existingMessages
            for message in incomingMessages {
                let key = "\(message.fromUser)|\(message.textContent)"
                if let count = seen[key], count > 0 {
                    seen[key] = count - 1
                } else {
                    merged.append(message)
                }
            }
            let renumbered = Array(merged.suffix(200)).enumerated().map { index, message in
                FigmaChatMessage(
                    id: index + 1, fromUser: message.fromUser, kind: message.kind,
                    time: message.time, photoAspect: message.photoAspect,
                    isProactiveInboxMessage: message.isProactiveInboxMessage,
                    proactiveMessageID: message.proactiveMessageID,
                    didCompleteUserTurn: message.didCompleteUserTurn,
                    isVivienneStoryEcho: message.isVivienneStoryEcho,
                    vivienneStoryEvent: message.vivienneStoryEvent,
                    spaceClosingID: message.spaceClosingID, contextDate: message.contextDate,
                    syncID: message.syncID, restoredFromServer: message.restoredFromServer,
                    syncIncomplete: message.syncIncomplete
                )
            }
            if let data = try? JSONEncoder().encode(renumbered) { return data }
            return incoming
        }
        // Favorites / id lists: union.
        if let existingList = existing as? [String], let incomingList = incoming as? [String] {
            return Array(Set(existingList).union(incomingList)).sorted()
        }
        // Dictionaries (nicknames, chat names): incoming wins per key.
        if let existingDict = existing as? [String: Any], let incomingDict = incoming as? [String: Any] {
            var merged = existingDict
            for (key, value) in incomingDict { merged[key] = value }
            return merged
        }
        // Everything else: the guest device was the one just used.
        return incoming
    }
}

// MARK: - Proactive Settings Store

enum ProactiveSettingsStore {
    private static let enabledPrefix = "velora.proactive.enabled."
    private static let stylePrefix = "velora.proactive.style."
    private static let legacyOwnerKey = "velora.proactive.legacyOwner"

    static var ownsLegacyPreferences: Bool {
        guard let account = BackendAuth.sessionUserID else { return false }
        return UserDefaults.standard.string(forKey: legacyOwnerKey) == account
    }

    static func isEnabled(for companionId: String) -> Bool {
        enabledValue(for: companionId) == true
    }

    static func wasDisabled(for companionId: String) -> Bool {
        enabledValue(for: companionId) == false
    }

    private static func enabledValue(for companionId: String) -> Bool? {
        read(prefix: enabledPrefix, companionId: companionId) as? Bool
    }

    static func setEnabled(_ enabled: Bool, for companionId: String) {
        write(enabled, prefix: enabledPrefix, companionId: companionId)
    }

    static func style(for companionId: String) -> String {
        read(prefix: stylePrefix, companionId: companionId) as? String ?? "balanced"
    }

    static func setStyle(_ style: String, for companionId: String) {
        write(style, prefix: stylePrefix, companionId: companionId)
    }

    static func claimLegacyPreferences(for account: String) {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: legacyOwnerKey) == nil { defaults.set(account, forKey: legacyOwnerKey) }
    }

    static func purge(account: String) {
        let defaults = UserDefaults.standard
        for prefix in [enabledPrefix, stylePrefix] {
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix + account + ".") {
                defaults.removeObject(forKey: key)
            }
            if defaults.string(forKey: legacyOwnerKey) == account {
                for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
                    // Account-scoped keys have a UUID followed by a full stop.
                    let suffix = key.dropFirst(prefix.count)
                    let owner = suffix.split(separator: ".", maxSplits: 1).first.flatMap { UUID(uuidString: String($0)) }
                    if owner == nil || !suffix.contains(".") { defaults.removeObject(forKey: key) }
                }
            }
        }
        if defaults.string(forKey: legacyOwnerKey) == account { defaults.removeObject(forKey: legacyOwnerKey) }
    }

    private static func read(prefix: String, companionId: String) -> Any? {
        guard let account = BackendAuth.sessionUserID else { return nil }
        let defaults = UserDefaults.standard
        if let value = defaults.object(forKey: prefix + account + "." + companionId) { return value }
        guard defaults.string(forKey: legacyOwnerKey) == account else { return nil }
        return defaults.object(forKey: prefix + companionId)
    }

    private static func write(_ value: Any, prefix: String, companionId: String) {
        guard let account = BackendAuth.sessionUserID else { return }
        UserDefaults.standard.set(value, forKey: prefix + account + "." + companionId)
    }
}

// MARK: - Nickname & official-override stores (owner decisions 2026-07-16)

/// Per-user nicknames (备注名): like a WeChat contact remark — the nickname
/// lives only on this device and replaces the character's name everywhere in
/// this user's UI. The character's real `displayName` is never modified, so
/// creators and other users are unaffected, and server sync / LLM prompts
/// keep using the real name.
@MainActor
@Observable
private final class CompanionNicknameStore {
    static let shared = CompanionNicknameStore()
    private static let key = "velora.companionNicknames"
    private var nicknames: [String: String]

    private init() {
        nicknames = (AccountLocalCache.dictionary(forLegacyKey: Self.key) as? [String: String]) ?? [:]
    }

    /// Re-read under the (possibly new) account namespace after sign-in,
    /// sign-out, or an account switch, so the previous account's nicknames
    /// never render for the next identity.
    func reloadForCurrentAccount() {
        nicknames = (AccountLocalCache.dictionary(forLegacyKey: Self.key) as? [String: String]) ?? [:]
    }

    func nickname(for companionId: String) -> String? {
        nicknames[companionId]
    }

    func setNickname(_ nickname: String?, for companionId: String) {
        let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            nicknames[companionId] = trimmed
        } else {
            nicknames.removeValue(forKey: companionId)
        }
        AccountLocalCache.set(nicknames, forLegacyKey: Self.key)
    }
}

/// Admin-only local edits to the built-in official roster. Officials are
/// compiled into the app binary, so owner edits are stored as override
/// copies applied at roster assembly, and owner deletes as hidden ids.
/// Device-local only — other users' installs still show the shipped roster.
@MainActor
enum OfficialOverrideStore {
    private static let overridesKey = "velora.officialOverrides"
    private static let hiddenKey = "velora.officialHiddenIds"

    static func overrides() -> [String: CompanionProfile] {
        guard let data = AccountLocalCache.data(forLegacyKey: overridesKey),
              let profiles = try? JSONDecoder().decode([CompanionProfile].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
    }

    static func saveOverride(_ profile: CompanionProfile) {
        var current = overrides()
        current[profile.id] = profile
        if let data = try? JSONEncoder().encode(Array(current.values)) {
            AccountLocalCache.set(data, forLegacyKey: overridesKey)
        }
    }

    static func removeOverride(_ id: String) {
        var current = overrides()
        guard current.removeValue(forKey: id) != nil else { return }
        if let data = try? JSONEncoder().encode(Array(current.values)) {
            AccountLocalCache.set(data, forLegacyKey: overridesKey)
        }
    }

    static func hiddenIds() -> Set<String> {
        Set(AccountLocalCache.stringArray(forLegacyKey: hiddenKey) ?? [])
    }

    static func hide(_ id: String) {
        var ids = hiddenIds()
        ids.insert(id)
        AccountLocalCache.set(Array(ids).sorted(), forLegacyKey: hiddenKey)
    }

    // A stable timestamp for the "public" default below — using Date() would
    // make officialRoster() return non-equal profiles every call and churn
    // SwiftUI. The exact value is irrelevant (nothing reads publishedAt).
    private static let seedPublishedAt = Date(timeIntervalSince1970: 1_700_000_000)

    /// The shipped official roster with this device's overrides and hides
    /// applied. Seeds without an override are presented as Public — they are
    /// system content visible to everyone, so the visibility UI must show
    /// "Public" and offer the takedown control consistently (owner
    /// unification 2026-07-19); an explicit override still wins.
    static func officialRoster() -> [CompanionProfile] {
        let over = overrides()
        let hidden = hiddenIds()
        return CompanionProfile.officialDiscover
            .filter { !hidden.contains($0.id) }
            .map { seed in
                // An override used to REPLACE the seed wholesale, which froze
                // every field at whatever the character looked like when its
                // avatar was last changed. Renaming Seraphine → Vesper in code
                // then had no effect on a device that had ever swapped her
                // avatar (owner report 2026-07-28). Only the parts the owner
                // actually edited — avatar and visibility — may win; text
                // fields always come from the current build.
                if let overridden = over[seed.id] {
                    return seed
                        .withAvatar(
                            overridden.avatarSource,
                            remoteURL: overridden.remoteAvatarURL,
                            referenceAssetID: overridden.avatarReferenceAssetID
                        )
                        .withPublishState(overridden.publishState)
                }
                if case .privateOnly = seed.publishState {
                    return seed.withPublishState(.published(
                        creatorDisplayName: "Velora",
                        publicSlug: seed.id,
                        publishedAt: seedPublishedAt
                    ))
                }
                return seed
            }
    }
}

extension CompanionProfile {
    var proactiveProfile: ProactiveCompanion {
        let avatar = publicAvatarReference
        return ProactiveCompanion(
            id: id, name: displayName, personality: systemPromptProfile, voiceID: voiceId,
            avatarURL: URL(string: avatar)?.scheme == "https" ? avatar : nil,
            visibility: isPubliclyVisible ? "public" : "private"
        )
    }
}

private extension CompanionProfile {
    /// Display name with the user's private nickname applied. Use for
    /// user-facing name text; keep `displayName` for prompts, sync,
    /// analytics, and anything another user could ever see.
    @MainActor
    var callName: String {
        CompanionNicknameStore.shared.nickname(for: id) ?? displayName
    }

    /// Copy with only `publishState` changed — every other field preserved.
    func withPublishState(_ state: CompanionPublishState) -> CompanionProfile {
        CompanionProfile(
            id: id,
            displayName: displayName,
            age: age,
            subtitle: subtitle,
            relationshipStyle: relationshipStyle,
            personalityTags: personalityTags,
            hobbies: hobbies,
            systemPromptProfile: systemPromptProfile,
            imageName: imageName,
            avatarSource: avatarSource,
            roomScene: roomScene,
            voiceId: voiceId,
            isOfficial: isOfficial,
            isUserCreated: isUserCreated,
            isPremium: isPremium,
            publishState: state,
            remoteAvatarURL: remoteAvatarURL,
            avatarReferenceAssetID: avatarReferenceAssetID
        )
    }

    /// Copy with a new avatar source and cloud URL — other fields preserved.
    /// `referenceAssetID` is the stable server asset ID of the NEW avatar
    /// (nil clears the old one — a stale ID must never outlive its avatar).
    func withAvatar(_ source: CompanionAvatarSource, remoteURL: String?, referenceAssetID: String?) -> CompanionProfile {
        CompanionProfile(
            id: id,
            displayName: displayName,
            age: age,
            subtitle: subtitle,
            relationshipStyle: relationshipStyle,
            personalityTags: personalityTags,
            hobbies: hobbies,
            systemPromptProfile: systemPromptProfile,
            imageName: imageName,
            avatarSource: source,
            roomScene: roomScene,
            voiceId: voiceId,
            isOfficial: isOfficial,
            isUserCreated: isUserCreated,
            isPremium: isPremium,
            publishState: publishState,
            remoteAvatarURL: remoteURL,
            avatarReferenceAssetID: referenceAssetID
        )
    }
}

#Preview {
    GlobalCompanionPrototypeRootView()
}

