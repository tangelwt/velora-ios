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
}
