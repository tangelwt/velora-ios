import SwiftUI
import ChatXCore
import ChatXIAP
import ChatXNetworking

/// 「充能中心」独立页面。和订阅付费墙完全分开：
/// - 订阅 = 包月 / 包年的 Plus / Pro
/// - 能量包 = 媒体生成、剧情、装扮、超额语音通用余额
///
/// 用户从「设置 → 充能中心」进入。买完不会跳订阅页面。
struct PackStorePage: View {

    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePref) private var themePref
    @State private var purchasingId: String? = nil
    @State private var toast: String? = nil

    private let coinPacks: [IAPProductCatalog.DisplayInfo]

    init() {
        self.coinPacks = IAPLocalizedCatalog.packs
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                header
                section(title: "能量包", subtitle: "一次性买，长期有效", products: coinPacks)
                coinRules
                Text("说明：能量与会员每月赠送额度独立累加。订阅期间也可以叠加使用。")
                    .font(.caption2)
                    .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Spacer(minLength: 40)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .scrollIndicators(.hidden)
        .themedBackground()
        .navigationTitle("充能中心")
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) {
            if let toast {
                Text(toast)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(AdaptiveColors.toastBackground(themePref)))
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("不想订阅？按次购买更灵活")
                .font(.headline)
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
            Text("能量可用于图片、视频、剧情、装扮和超额语音。买了不会过期。")
                .font(.footnote)
                .foregroundStyle(AdaptiveColors.secondaryText(themePref))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var coinRules: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("消耗规则")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
            VStack(alignment: .leading, spacing: 6) {
                ruleRow("播放语音", "\(IAPProductCatalog.extraTTSMessageCost) 能量")
                ruleRow("高级图片", "\(IAPProductCatalog.premiumImageCost) 能量")
                ruleRow("5 秒视频", "\(IAPProductCatalog.video5sCost) 能量")
                ruleRow("10 秒视频（Pro）", "\(IAPProductCatalog.video10sCost) 能量")
                ruleRow("超额语音", "\(IAPProductCatalog.extraTTSMessageCost) 能量/条")
            }
            .font(.caption)
            .foregroundStyle(AdaptiveColors.secondaryText(themePref))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(AdaptiveColors.subtleCardFill(themePref))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(AdaptiveColors.subtleCardStroke(themePref), lineWidth: 1))
        )
    }

    private func ruleRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).fontWeight(.semibold)
        }
    }

    // MARK: Section

    private func section(title: String, subtitle: String, products: [IAPProductCatalog.DisplayInfo]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                Spacer()
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
            }
            VStack(spacing: 0) {
                ForEach(products.indices, id: \.self) { idx in
                    packRow(products[idx])
                    if idx < products.count - 1 {
                        Divider().background(AdaptiveColors.hairline(themePref)).padding(.leading, 16)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(AdaptiveColors.subtleCardFill(themePref))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(AdaptiveColors.subtleCardStroke(themePref), lineWidth: 1))
            )
        }
    }

    private func packRow(_ pack: IAPProductCatalog.DisplayInfo) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(pack.title)
                    .font(.subheadline)
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                if let perCount = perItemHint(for: pack.id) {
                    Text(perCount)
                        .font(.caption2)
                        .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                }
            }
            Spacer()
            Text(pack.displayPrice)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AdaptiveColors.primaryText(themePref))
            Button {
                Task { await buy(pack) }
            } label: {
                if purchasingId == pack.id {
                    ProgressView()
                        .frame(width: 64, height: 30)
                } else {
                    Text("购买")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 30)
                        .background(Capsule().fill(AuroraGradient.primary))
                }
            }
            .disabled(purchasingId != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: Buy

    @MainActor
    private func buy(_ pack: IAPProductCatalog.DisplayInfo) async {
        // Energy packs credit the real account's wallet; signed out
        // there is no wallet to credit.
        guard BackendAuth.isSignedIn else {
            await showToast("Sign in with Apple to buy Energy")
            return
        }
        purchasingId = pack.id
        defer { purchasingId = nil }
        let iap = DependencyContainer.live.iapService
        // Bind the receipt to the buying account: sync happens via the
        // Transaction.updates listener, which must not attribute it to
        // whoever is signed in when StoreKit delivers it.
        AppEntitlements.shared.beginPurchase(account: BackendAuth.sessionUserID)
        defer { AppEntitlements.shared.endPurchase() }
        do {
            let result = try await iap.purchase(productId: pack.id)
            switch result {
            case .success:
                await showToast("购买成功，次数已发放")
            case .userCancelled:
                break  // 用户取消不弹任何提示
            case .pending:
                await showToast("购买待审核（Ask to Buy 等家长批准）")
            case .verificationFailed:
                await showToast("购买验证失败，请稍后再试")
            case .productUnavailable:
                await showToast("App Store 暂时取不到该商品，请稍后再试")
            }
        } catch {
            await showToast("购买失败：\(error.localizedDescription)")
        }
    }

    @MainActor
    private func showToast(_ text: String) async {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { toast = text }
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        withAnimation(.easeOut(duration: 0.25)) { toast = nil }
    }

    // MARK: Hint helpers

    private func perItemHint(for productId: String) -> String? {
        switch productId {
        case IAPProductCatalog.coinPackTiny:   return "入门体验包"
        case IAPProductCatalog.coinPackSmall:  return "适合轻量图片生成"
        case IAPProductCatalog.coinPackMedium: return "适合图片和少量语音"
        case IAPProductCatalog.coinPackLarge:  return "主推包，适合持续创作"
        case IAPProductCatalog.coinPackWhale:  return "高频创作更划算"
        case IAPProductCatalog.coinPackLegend: return "最大能量包，单价最低"
        default:                               return nil
        }
    }
}
