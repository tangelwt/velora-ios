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
    @AppStorage("chatx.theme") private var themePref: ThemePref = .pureWhite
    @AppStorage(AgeGate.confirmedVersionKey) private var ageGateConfirmedVersion: Int = 0
    @AppStorage(ThirdPartyAIConsent.confirmedVersionKey) private var aiConsentVersion: Int = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var accountRecoveryNotice: AccountRecoveryNotice?
    @State private var accountRecoveryNoticeShown = false
    @State private var recoveryCredentialInput = ""
    @State private var showAppleRecovery = false
    @State private var isRecoveringWithApple = false
    @State private var appleRecoveryFailed = false

    init() {
        // 立刻同步主题到 UIKit，避免启动时深色闪屏
        let raw = UserDefaults.standard.string(forKey: "chatx.theme") ?? "pureWhite"
        let isWhite = raw == "pureWhite"
        // 设置窗口背景色，防止 SwiftUI 第一帧渲染前出现黑色/深色闪烁
        let windowBg: UIColor = isWhite
            ? .white
            : UIColor(red: 0.063, green: 0.043, blue: 0.118, alpha: 1)
        UIWindow.appearance().backgroundColor = windowBg
        UIWindow.appearance().overrideUserInterfaceStyle = isWhite ? .light : .dark
        if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            windowScene.windows.forEach {
                $0.overrideUserInterfaceStyle = isWhite ? .light : .dark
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
                .preferredColorScheme(themePref == .pureWhite ? .light : .dark)
                .injectTheme()
                .task(id: ageGateConfirmedVersion * 100 + aiConsentVersion) {
                    // Age gate + third-party AI consent first: no session,
                    // billing, or sync work runs before both. Confirming
                    // bumps a stored version, which re-runs this task.
                    guard ageGateConfirmedVersion >= AgeGate.currentVersion,
                          aiConsentVersion >= ThirdPartyAIConsent.currentVersion else { return }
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
                    await AppleAuthManager.shared.restoreByDeviceId()
                    syncCompanionsToServer()
                    // Pushes tapped/arrived before the gates were queued
                    // without fetching; replay them now.
                    ProactiveInbox.shared.authenticationChanged()
                }
                .onChange(of: scenePhase) { phase in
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
                ) { notice in
                    if notice != .identityProofRequired {
                        TextField("Recovery credential", text: $recoveryCredentialInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Recover Account") { submitRecoveryCredential() }
                    }
                    if notice != .accountRecoveryRequired {
                        Button("Verify with Apple") {
                            appleRecoveryFailed = false
                            showAppleRecovery = true
                        }
                    }
                    Button("Cancel", role: .cancel) { recoveryCredentialInput = "" }
                } message: { notice in
                    if notice == .identityProofRequired {
                        Text("We couldn't verify your account with the App Store, so we didn't sign you in as a new guest. Please check your App Store sign-in and reopen Velora, or contact support to recover your account.")
                    } else {
                        Text("We couldn't verify this device's account, so we didn't sign you in as a new guest. Your data is preserved on our server. If support gave you a recovery credential, enter it below.")
                    }
                }
                .sheet(isPresented: $showAppleRecovery) {
                    appleRecoverySheet
                }
        }
        .modelContainer(PersistenceController.shared.container)
    }

    /// Why bootstrap refused to sign in and needs the recovery prompt
    /// instead of silently continuing as a new guest.
    private enum AccountRecoveryNotice: Identifiable {
        case identityProofRequired
        case accountRecoveryRequired
        case guestCredentialRequired

        var id: Self { self }
    }

    private func submitRecoveryCredential() {
        let credential = recoveryCredentialInput.trimmingCharacters(in: .whitespacesAndNewlines)
        recoveryCredentialInput = ""
        guard !credential.isEmpty else { return }
        BackendSession.shared.storeGuestCredential(credential)
        // Allow the prompt to reappear if the credential is rejected.
        accountRecoveryNoticeShown = false
        Task { await refreshGatewaySession() }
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
              let installationID = UUID(uuidString: PushNotificationManager.userId),
              case .success(let authorization) = result,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = credential.identityToken,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            appleRecoveryFailed = true
            return
        }
        appleRecoveryFailed = false
        isRecoveringWithApple = true
        Task {
            defer { isRecoveringWithApple = false }
            do {
                let account = try await BackendSession.shared.recoverGuestCredential(
                    installationID: installationID, identityToken: token
                )
                guard account.userId == BackendAuth.sessionUserID else { throw BackendSessionError.accountChanged }
                showAppleRecovery = false
                AppleAuthManager.shared.handleAuthorization(result)
                refreshAuthenticatedServices()
            } catch {
                appleRecoveryFailed = true
            }
        }
    }

    @MainActor
    private func refreshGatewaySession() async {
        guard container.billingService != nil,
              let installationID = UUID(uuidString: PushNotificationManager.userId) else { return }
        do {
            _ = try await BackendSession.shared.bootstrap(installationID: installationID)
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
        case .accountRecoveryRequired:
            accountRecoveryNotice = .accountRecoveryRequired
        case .guestCredentialRequired:
            accountRecoveryNotice = .guestCredentialRequired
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
