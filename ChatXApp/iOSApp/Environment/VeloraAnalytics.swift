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

    // MARK: - Vivienne shared experience

    static func viviennePilotExposure(treatment: Bool) {
        log("vivienne_217_exposed", ["cohort": treatment ? "story" : "ordinary_chat"])
    }

    static func vivienneStoryStarted(entry: String) {
        log("vivienne_217_started", ["entry": entry])
    }

    static func vivienneStorySignal(option: String) {
        log("vivienne_217_act1_signal", ["option": option])
    }

    static func vivienneStoryBranch(_ branch: String) {
        log("vivienne_217_act1_branch", ["branch": branch])
    }

    static func vivienneStoryCompleted(branch: String, boundary: String) {
        log("vivienne_217_act2_completed", ["branch": branch, "boundary": boundary])
    }

    static func vivienneStoryEcho(kind: String, branch: String?) {
        log("vivienne_217_echo", ["kind": kind, "branch": branch ?? "unknown"])
    }

    static func vivienneStoryFollowUp() {
        log("vivienne_217_echo_followup")
    }

    static func viviennePilotReturn(treatment: Bool, played: Bool) {
        log("vivienne_217_return_7d", ["cohort": treatment ? "story" : "ordinary_chat", "completed": played ? 1 : 0])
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

    static func energySpent(action: String, cost: Int, companionId: String) {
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
