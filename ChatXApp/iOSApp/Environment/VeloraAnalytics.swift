import ChatXCore
import ChatXIAP
import CryptoKit
import Foundation
import FirebaseAnalytics
import FirebaseCore

@MainActor
enum VeloraAnalytics {

    /// Firebase is configured only after the age gate and third-party AI
    /// consent pass (batch 3 self-check): before that, no analytics SDK
    /// is initialized and every event below is dropped. Idempotent —
    /// safe to call on every gated bootstrap.
    private static var isConfigured = false

    static func configureIfNeeded() {
        guard !isConfigured else { return }
        FirebaseApp.configure()
        isConfigured = true
        appLaunched()
    }

    // MARK: - Core Events

    static func appLaunched() {
        log("app_launched")
    }

    static func onboardingCompleted() {
        log("onboarding_completed")
    }

    // MARK: - Companion Events

    static func companionViewed(id: String, name: String, isOfficial: Bool) {
        log("companion_viewed", [
            "is_official": isOfficial ? "true" : "false"
        ])
    }

    static func companionChatStarted(id: String, name: String) {
        log("chat_started")
    }

    static func messageSent(companionId: String, characterCount: Int) {
        log("message_sent", [
            "char_count": characterCount
        ])
    }

    static func companionCreated(id: String, name: String) {
        log("companion_created")
    }

    static func companionDeleted(id: String) {
        log("companion_deleted")
    }

    // MARK: - Proactive Messages

    static func proactiveTurnAccepted(enabled: Bool) {
        log("proactive_turn_accepted", ["role_enabled": enabled ? 1 : 0])
    }

    static func proactiveRegistration(succeeded: Bool) {
        log("proactive_device_registration", ["success": succeeded ? 1 : 0])
    }

    static func proactiveForegroundReceipt() {
        log("proactive_foreground_receipt")
    }

    static func proactiveEnabled(companionId: String, style: String) {
        log("proactive_enabled", [
            "style": style
        ])
    }

    static func proactiveDisabled(companionId: String) {
        proactiveMessagesTurnedOff(scope: "role")
    }

    static func proactiveMessagesTurnedOff(scope: String) {
        log("proactive_disabled", ["scope": scope])
    }

    static func proactiveFollowUpChat() {
        log("proactive_follow_up_chat")
    }

    static func proactivePushOpened(companionId: String) {
        log("proactive_push_opened")
    }

    // Preserve the pilot event names. Only enum values and flags, never memory/chat text.
    enum StoryEvent: String {
        case exposed, started, echo
        case signal = "act1_signal"
        case branch = "act1_branch"
        case completed = "act2_completed"
        case followUp = "echo_followup"
        case returned = "revisit_1_7d"
    }

    static func story(_ role: FlagshipRole, _ event: StoryEvent, _ fields: [String: Any] = [:]) {
        var parameters = fields
        parameters["character"] = role.rawValue
        log(role.storyID + "_" + event.rawValue, parameters)
    }

    // A page revisit is not a D7 conversation. No user text or memory values.
    static func relationship(_ event: SpaceRelationship.Event?) {
        guard let event else { return }
        log(event.rawValue, ["character": "vivienne", "pilot": "bar_key_monday_v1"])
    }

    // MARK: - Media Generation

    static func imageGenerated(companionId: String, quality: String) {
        log("image_generated", [
            "quality": quality
        ])
    }

    static func videoSubmitted(companionId: String, durationSeconds: Int) {
        log("video_submitted", [
            "duration_s": durationSeconds
        ])
    }

    // MARK: - Monetization

    static func chatCompleted(kind: String, prompted: Bool, guest: Bool) {
        log("chat_turn_completed", ["kind": kind, "prompted": prompted ? 1 : 0,
                                    "identity": guest ? "guest" : "account"])
    }

    static func purchaseStep(product: String, step: String) {
        log("checkout_step", ["product": product, "step": step])
    }

    static func restoreResult(verified: Bool) {
        log("restore_result", ["verified": verified ? 1 : 0])
    }

    // Direct checkouts only. Do not treat restoration, a renewal, a trial
    // or a sandbox receipt as evidence of revenue. Never upload a receipt ID.
    static func verifiedCheckout(_ transaction: VerifiedTransaction) {
        guard isConfigured, transaction.revocationDate == nil else { return }
        let product = transaction.productId
        guard transaction.environment == .production, transaction.transactionId != 0 else {
            purchaseStep(product: product, step: "nonproduction_or_unknown")
            return
        }
        let defaults = UserDefaults.standard
        let key = "velora.checkout.reported.v1"
        let marker = Data(SHA256.hash(data: Data("checkout:\(transaction.transactionId)".utf8))).base64EncodedString()
        var recent = defaults.stringArray(forKey: key) ?? []
        guard !recent.contains(marker) else { return }
        recent.append(marker)
        defaults.set(Array(recent.suffix(128)), forKey: key)
        purchaseStep(product: product, step: "verified")
        if product == IAPProductCatalog.proMonthly || product == IAPProductCatalog.proYearly {
            subscriptionStarted(plan: "pro", period: product == IAPProductCatalog.proMonthly ? "month" : "year")
        } else if let grant = IAPProductCatalog.creditGrant(for: product) {
            energyPurchased(packId: product, amount: grant.count)
        }
    }

    static func paywallViewed(source: String) {
        log("paywall_viewed", ["source": source])
    }

    static func subscriptionStarted(plan: String, period: String) {
        log("subscription_started", [
            "plan": plan,
            "period": period
        ])
    }

    static func energyPurchased(packId: String, amount: Int) {
        log("energy_purchased", [
            "pack_id": packId,
            "amount": amount
        ])
    }

    static func energySpent(action: String, cost: Int) {
        log("energy_spent", [
            "action": action,
            "cost": cost
        ])
    }

    // MARK: - Auth

    static func appleSignInCompleted() {
        log("apple_sign_in_completed")
    }

    static func accountRestored() {
        log("account_restored")
    }

    // MARK: - Voice

    static func voiceCallStarted(companionId: String) {
        log("voice_call_started")
    }

    static func voiceCallEnded(companionId: String, durationSeconds: Int) {
        log("voice_call_ended", [
            "duration_s": durationSeconds
        ])
    }

    // MARK: - Engagement

    static func screenViewed(_ screenName: String) {
        log("screen_view", [
            "screen_name": screenName
        ])
    }

    static func sessionDuration(seconds: Int) {
        log("session_duration", ["duration_s": seconds])
    }

    // MARK: - User Properties

    static func setUserTier(_ tier: String) {
        guard isConfigured else { return }
        Analytics.setUserProperty(tier, forName: "user_tier")
    }

    static func setCompanionCount(_ count: Int) {
        guard isConfigured else { return }
        Analytics.setUserProperty("\(count)", forName: "companion_count")
    }

    // MARK: - Internal

    private static func log(_ event: String, _ params: [String: Any]? = nil) {
        guard isConfigured else { return }
        Analytics.logEvent(event, parameters: params)
    }
}
