import SwiftUI
import SwiftData
import AVFoundation
import AuthenticationServices
import ChatXCore
import ChatXStorage
import ChatXNetworking

/// The app entry point.
@main
struct ChatXAppMain: App {

    @UIApplicationDelegateAdaptor(VeloraAppDelegate.self) var appDelegate
    @State private var container: DependencyContainer = .live
    @AppStorage(AgeGate.confirmedVersionKey) private var ageGateConfirmedVersion: Int = 0
    @AppStorage(ThirdPartyAIConsent.confirmedVersionKey) private var aiConsentVersion: Int = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var accountRecoveryNotice: AccountRecoveryNotice?
    @State private var accountRecoveryNoticeShown = false
    @State private var showAppleRecovery = false
    @State private var isRecoveringWithApple = false
    @State private var appleRecoveryFailed = false

    init() {
        // All three RootView destinations use a dark interface. Keep the
        // launch backdrop preference separate from system controls and input.
        let raw = UserDefaults.standard.string(forKey: "chatx.theme") ?? "pureWhite"
        let isWhite = raw == "pureWhite"
        // 设置窗口背景色，防止 SwiftUI 第一帧渲染前出现黑色/深色闪烁
        let windowBg: UIColor = isWhite
            ? .white
            : UIColor(red: 0.063, green: 0.043, blue: 0.118, alpha: 1)
        UIWindow.appearance().backgroundColor = windowBg
        UIWindow.appearance().overrideUserInterfaceStyle = .dark
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            windowScene.windows.forEach {
                $0.overrideUserInterfaceStyle = .dark
                $0.backgroundColor = windowBg
            }
        }
        // Default audio session = plain media playback, so chat-bubble TTS
        // plays at full media volume. The playAndRecord + voiceChat session
        // (system AEC, but with iOS's much quieter "call volume" curve) is now
        // scoped to voice/live calls only — see CallAudioSession in
        // GlobalCompanionPrototypeView, which flips it on at call start and
        // restores playback mode on hang-up. Keeping voiceChat active app-wide
        // was why TTS was inaudible below ~max hardware volume.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            print("[AudioSession] Setup failed: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .modifier(AppVersionGateModifier())
                .modifier(DarkKeyboard())
                .environment(\.dependencyContainer, container)
                .preferredColorScheme(.dark)
                .injectTheme()
                .task(id: scenePhase == .active && ageGateConfirmedVersion >= AgeGate.currentVersion &&
                      aiConsentVersion >= ThirdPartyAIConsent.currentVersion) {
                    guard scenePhase == .active, AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed else { return }
                    while !Task.isCancelled {
                        await SpaceControlCenter.shared.refresh()
                        do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    }
                }
                .task(id: ageGateConfirmedVersion * 100 + aiConsentVersion) {
                    // Age gate + third-party AI consent first: no session,
                    // billing, or sync work runs before both. Confirming
                    // bumps a stored version, which re-runs this task.
                    guard ageGateConfirmedVersion >= AgeGate.currentVersion,
                          aiConsentVersion >= ThirdPartyAIConsent.currentVersion else { return }
                    // Cache the bundled spaces to the phone in the
                    // background (fixed voice lines + remote scene
                    // pictures) so entering a space never waits on a
                    // download. Utility priority, never blocks launch.
                    BundledSpaceAssetPrefetch.start()
                    // Third-party SDKs and billing listeners start only
                    // now that both gates have passed (batch 3 self-check).
                    VeloraAnalytics.configureIfNeeded()
                    await container.iapService.start()
                    // Session first: every billing/entitlement call needs the
                    // bearer token, and the companion screen's own .task starts
                    // refreshing the account in parallel with this one. Waiting
                    // on compliance first meant that refresh usually ran
                    // token-less and mis-read a Pro user as free.
                    await refreshGatewaySession()
                    try? await container.compliance.refresh()
                    VideoJobManager.shared.bootstrap()
                    AppEntitlements.shared.bind(
                        to: container.iapService,
                        billing: container.billingService
                    )
                    await AppEntitlements.shared.reconcile()
                    // TabView can leave a distant page unmounted. Plan its next
                    // episode too, without reloading the already visible pages.
                    if scenePhase == .active {
                        Task(priority: .utility) {
                            _ = await SpaceBackgroundDownloads.shared.refresh(onlyMissing: true)
                        }
                    }
                    // Real account only; signed out there is nothing
                    // server-side to restore or sync.
                    await AppleAuthManager.shared.restoreByDeviceId()
                    syncCompanionsToServer()
                    // Pushes tapped/arrived before the gates were queued
                    // without fetching; replay them now.
                    ProactiveInbox.shared.authenticationChanged()
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .background { SpaceBackgroundDownloads.shared.schedule() }
                    guard phase == .active, AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed else { return }
                    Task { await refreshGatewaySession() }
                }
                .onChange(of: AppEntitlements.shared.tier) { _, _ in
                    guard AgeGate.isConfirmed, ThirdPartyAIConsent.isConfirmed else { return }
                    refreshAuthenticatedServices()
                }
                .alert(
                    "Account Recovery Needed",
                    isPresented: Binding(
                        get: { accountRecoveryNotice != nil },
                        set: { if !$0 { accountRecoveryNotice = nil } }
                    ),
                    presenting: accountRecoveryNotice
                ) { _ in
                    Button("Verify with Apple") {
                        appleRecoveryFailed = false
                        showAppleRecovery = true
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in
                    Text("We couldn't verify your account with the App Store. Sign in with the Apple Account you linked to Velora to continue; your chats and characters on this device are preserved either way.")
                }
                .sheet(isPresented: $showAppleRecovery) {
                    appleRecoverySheet
                }
        }
        .modelContainer(PersistenceController.shared.container)
    }

    /// Bootstrap could not prove the real account on this device and
    /// needs Apple sign-in instead of silently continuing signed out.
    private enum AccountRecoveryNotice: Identifiable {
        case identityProofRequired

        var id: Self { self }
    }

    private var appleRecoverySheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Account Recovery Needed").font(.headline)
            Text("Sign in with the Apple Account you already linked to Velora.")
            SignInWithAppleButton(
                .signIn,
                onRequest: { $0.requestedScopes = [.fullName, .email] },
                onCompletion: { completeAppleRecovery($0) }
            )
            .frame(height: 46)
            if isRecoveringWithApple {
                ProgressView()
            }
            if appleRecoveryFailed {
                Text("Account verification failed. Try again or contact support.")
                    .foregroundStyle(.secondary)
            }
            Button("Cancel", role: .cancel) { showAppleRecovery = false }
        }
        .disabled(isRecoveringWithApple)
        .padding(24)
        .presentationDetents([.medium])
        .interactiveDismissDisabled(isRecoveringWithApple)
    }

    @MainActor
    private func completeAppleRecovery(_ result: Result<ASAuthorization, Error>) {
        if case .failure(let error) = result, (error as? ASAuthorizationError)?.code == .canceled { return }
        guard !isRecoveringWithApple,
              case .success(let authorization) = result,
              authorization.credential is ASAuthorizationAppleIDCredential else {
            appleRecoveryFailed = true
            return
        }
        // Recovery is ordinary Apple sign-in now: the link flow resumes
        // the real account and merges any guest-local assets into it.
        showAppleRecovery = false
        AppleAuthManager.shared.handleAuthorization(result)
        refreshAuthenticatedServices()
    }

    @MainActor
    private func refreshGatewaySession() async {
        guard container.billingService != nil,
              let installationID = UUID(uuidString: PushNotificationManager.userId) else { return }
        do {
            let result = try await BackendSession.shared.bootstrap(installationID: installationID)
            if case .guestLocal = result {
                // Signed out: fold any legacy guest namespace into
                // guest-local so its chats/creations stay visible.
                AppleAuthManager.shared.migratePendingLegacyGuestIfNeeded()
            }
            refreshAuthenticatedServices()
        } catch let error as BackendSessionError {
            print("[Session] Bootstrap failed: \(error)")
            presentAccountRecoveryNoticeIfNeeded(for: error)
        } catch {
            print("[Session] Bootstrap failed: \(error)")
        }
    }

    @MainActor
    private func refreshAuthenticatedServices() {
        // Account services only run signed in; ProactivePreferencesStore
        // still gets its refresh so its account (and the root UI) tracks
        // sign-in/sign-out, but it fetches nothing signed out.
        guard BackendAuth.isSignedIn else {
            Task { await ProactivePreferencesStore.shared.refresh() }
            return
        }
        if let account = AccountLocalCache.accountID {
            AppleAuthManager.shared.repairGuestStoryIDsIfNeeded(account: account)
        }
        ChatUploadQueue.shared.retryPending()
        CompanionMemorySync.shared.retryPending()
        Task {
            let proactive = ProactivePreferencesStore.shared
            await proactive.refresh()
            await proactive.retryCompletedChats()
            await PushNotificationManager.shared.prepareRemoteNotifications()
            if let preferences = proactive.preferences {
                await ProactiveInbox.shared.sync(preferences.inboxCompanions, expectedAccount: proactive.account)
            }
        }
    }

    /// Shows the account-recovery prompt at most once per launch; bootstrap
    /// also runs on every foreground, and a locked account would otherwise
    /// re-alert each time.
    @MainActor
    private func presentAccountRecoveryNoticeIfNeeded(for error: BackendSessionError) {
        guard !accountRecoveryNoticeShown else { return }
        switch error {
        case .identityProofRequired:
            accountRecoveryNotice = .identityProofRequired
        default:
            return
        }
        accountRecoveryNoticeShown = true
    }

    private func syncCompanionsToServer() {
        // Only the signed-in account's own creations may sync, and only
        // while that account is still the session: a deleted or previous
        // account's local profiles must never be uploaded under a new
        // identity.
        guard let account = AccountLocalCache.accountID else { return }
        // Load this account's profiles now, not inside the detached task:
        // profileStore() resolves the CURRENT account, so a switch before
        // the task runs would read (and claim legacy data for) the wrong
        // namespace.
        let userCreated = (try? AccountLocalCache.profileStore().loadUserCreatedProfiles()) ?? []
        let all = CompanionProfile.officialDiscover + userCreated
        Task.detached {
            for c in all {
                guard BackendAuth.sessionUserID == account else { return }
                await PushNotificationManager.shared.syncCompanion(
                    id: c.id,
                    name: c.displayName,
                    personality: c.systemPromptProfile,
                    voiceId: c.voiceId,
                    visibility: c.isPubliclyVisible ? "public" : "private",
                    expectedAccount: account
                )
            }
        }
    }
}

// UIKit owns keyboard translucency. Set the input trait without changing the
// app's selected palette. Reapply after another app has used a light keyboard.
struct DarkKeyboard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) {
                apply(to: $0.object as? UIView)
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) {
                apply(to: $0.object as? UIView)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.activationState == .foregroundActive {
                    for window in scene.windows where window.isKeyWindow {
                        apply(to: firstResponder(in: window), refresh: true)
                    }
                }
            }
    }

    private func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for child in view.subviews {
            if let found = firstResponder(in: child) { return found }
        }
        return nil
    }

    private func apply(to view: UIView?, refresh: Bool = false) {
        guard let view, view.isFirstResponder else { return }
        if let field = view as? UITextField {
            guard refresh || field.keyboardAppearance != .dark else { return }
            field.keyboardAppearance = .dark
        } else if let editor = view as? UITextView {
            guard refresh || editor.keyboardAppearance != .dark else { return }
            editor.keyboardAppearance = .dark
        } else { return }
        view.reloadInputViews()
    }
}
