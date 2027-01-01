import Foundation
import ChatXCore
import ChatXCompliance
import ChatXNetworking
import ChatXAudio
import ChatXIAP

/// Composition root for the iOS App（Phase 1.4：接入真实 API）。
public final class DependencyContainer: Sendable {

    public let compliance: ComplianceProfileService
    public let region: Region
    public let llmService: any LLMService
    public let imageService: any ImageService
    public let videoService: any VideoService
    public let creatorCompanionService: any CreatorCompanionService
    public let nameSuggestionService: any NameSuggestionService
    public let avatarGenerationService: any AvatarGenerationService
    public let ttsService: VeloraTTSService
    public let iapService: any IAPService
    public let billingService: (any BillingService)?

    public init(
        compliance: ComplianceProfileService = InMemoryComplianceProfileService(),
        region: Region = .current
    ) {
        self.compliance = compliance
        self.region = region

        // Info.plist 设置 `VELORA_GATEWAY_URL` 即启用 Velora Gateway；
        // 旧 `CHATX_GATEWAY_URL` 作为迁移期 fallback。没设置则使用 mock，不再直连上游 API。
        let useBackend: Bool = {
            let raw = (Bundle.main.infoDictionary?["VELORA_GATEWAY_URL"] as? String)
                ?? (Bundle.main.infoDictionary?["CHATX_GATEWAY_URL"] as? String)
                ?? ""
            return !raw.isEmpty && !raw.hasPrefix("$(")
        }()

        if useBackend {
            // 所有外部 API 调用走 Backend，App 端不持有 key
            self.llmService = BackendLLMService()
            self.imageService = BackendImageService()
            self.videoService = BackendVideoService()
            self.creatorCompanionService = BackendCreatorCompanionService()
            self.nameSuggestionService = LocalNameSuggestionService()
            self.avatarGenerationService = BackendAvatarGenerationService(imageService: self.imageService)
            self.billingService = BackendBillingService()
        } else {
            self.llmService = MockLLMService()
            self.imageService = MockImageService()
            self.videoService = MockVideoService()
            self.creatorCompanionService = MockCreatorCompanionService()
            self.nameSuggestionService = LocalNameSuggestionService()
            self.avatarGenerationService = MockAvatarGenerationService()
            self.billingService = nil
        }

        // TTS 同样只走 Gateway；未配置 Gateway 时保持无声文本模式。
        if useBackend {
            self.ttsService = VeloraTTSService(config: VeloraTTSService.Config(
                backendBaseURL: GatewayBaseURL.current,
                accountIDProvider: { BackendAuth.sessionUserID },
                authorizationHeaderProvider: { BackendAuth.authorizationHeader }
            ))
        } else {
            self.ttsService = VeloraTTSService(config: VeloraTTSService.Config(
                appId: "", accessToken: ""
            ))
        }

        // IAP — Phase 1.4 起切到 StoreKit 2 实现。
        // 必须用单例（Transaction.updates listener 由 start() 在年龄门+
        // 第三方 AI 同意通过后启动，多实例会丢消息）。
        // appAccountToken is the real account id, and only that:
        // signed out it stays unset (StoreKit still identifies the
        // purchase by its transaction identity, which sign-in later
        // maps onto the account). Never substitute the installation /
        // device id — that impersonated an account that does not exist.
        self.iapService = LiveIAPService(appAccountTokenProvider: {
            BackendAuth.sessionUserID.flatMap(UUID.init(uuidString:))
        })
    }

    /// Default app-wide container.
    public static let live = DependencyContainer()
}
