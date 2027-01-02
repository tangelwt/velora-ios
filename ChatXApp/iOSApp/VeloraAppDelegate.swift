import UIKit

class VeloraAppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Firebase/Analytics deliberately NOT configured here: nothing is
        // sent to third parties before the age gate + third-party AI
        // consent (batch 3 self-check). ChatXAppMain calls
        // VeloraAnalytics.configureIfNeeded() once both gates pass.
        // Registering the notification delegate sends nothing by itself;
        // push handling is gated in PushNotificationManager.
        SpaceBackgroundDownloads.shared.register()
        PushNotificationManager.shared.configureNotificationHandling()
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushNotificationManager.shared.didRegisterToken(deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        PushNotificationManager.shared.didFailToRegister(error)
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        SpaceBackgroundDownloads.shared.reconnect(identifier, completion: completionHandler)
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        guard (userInfo["velora"] as? [String: Any])?["type"] as? String == "space_refresh",
              PushMasterSwitch.isOn, AccountLocalCache.accountID != nil, SpaceBackgroundDownloads.allowed else {
            completionHandler(.noData)
            return
        }
        let work = Task { @MainActor in await SpaceBackgroundDownloads.shared.refresh() }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { work.cancel() }
        }
        Task { @MainActor in
            let queued = await work.value
            timeout.cancel()
            completionHandler(queued ? .newData : .noData)
        }
    }
}
