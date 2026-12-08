import SwiftUI
import SwiftData
import AVFoundation
import ChatXCore
import ChatXStorage
import ChatXNetworking

/// The app entry point.
@main
struct ChatXAppMain: App {

    @UIApplicationDelegateAdaptor(VeloraAppDelegate.self) var appDelegate
    @State private var container: DependencyContainer = .live
    @AppStorage("chatx.theme") private var themePref: ThemePref = .pureWhite
    @Environment(\.scenePhase) private var scenePhase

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

        // Make tab bar adaptive to theme
        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithDefaultBackground()
        if themePref == .pureWhite {
            tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialLight)
            tabAppearance.backgroundColor = UIColor.white.withAlphaComponent(0.8)
        } else {
            tabAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            tabAppearance.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        }
        tabAppearance.shadowColor = .clear
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.dependencyContainer, container)
                .preferredColorScheme(themePref == .pureWhite ? .light : .dark)
                .injectTheme()
                .task {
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
                }
                .onChange(of: scenePhase) { phase in
                    guard phase == .active else { return }
                    Task { await refreshGatewaySession() }
                }
        }
        .modelContainer(PersistenceController.shared.container)
    }

    private func refreshGatewaySession() async {
        guard container.billingService != nil,
              let installationID = UUID(uuidString: PushNotificationManager.userId) else { return }
        do {
            _ = try await BackendSession.shared.bootstrap(installationID: installationID)
            Task {
                let proactive = ProactivePreferencesStore.shared
                await proactive.refresh()
                await proactive.retryCompletedChats()
                await PushNotificationManager.shared.prepareRemoteNotifications()
                if let preferences = proactive.preferences {
                    await ProactiveInbox.shared.sync(preferences.inboxCompanions, expectedAccount: proactive.account)
                }
            }
        } catch {
            print("[Session] Bootstrap failed: \(error)")
        }
    }

    private func syncCompanionsToServer() {
        Task.detached {
            let userCreated = (try? CompanionProfileStore().loadUserCreatedProfiles()) ?? []
            let all = CompanionProfile.officialDiscover + userCreated
            for c in all {
                await PushNotificationManager.shared.syncCompanion(
                    id: c.id,
                    name: c.displayName,
                    personality: c.systemPromptProfile,
                    voiceId: c.voiceId,
                    visibility: c.isPubliclyVisible ? "public" : "private"
                )
            }
        }
    }
}
