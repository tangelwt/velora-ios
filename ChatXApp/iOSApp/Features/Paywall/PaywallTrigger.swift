import Foundation
import ChatXCore

/// Why the paywall is being shown. Drives the headline / value prop / recommended tier.
///
/// Region-specific copy is selected at compile time via `#if REGION_CN`. CN-Release
/// binaries contain only Chinese strings; Global-Release binaries contain only English
/// strings.
public enum PaywallTrigger: Sendable, Equatable, Identifiable {

    case smartAssistantQuota
    case companionQuota
    case imageQuota
    case proGated(featureName: String)
    case manualUpgrade
    case modelGated(modelName: String)

    public var id: String {
        switch self {
        case .smartAssistantQuota: return "smartAssistantQuota"
        case .companionQuota:      return "companionQuota"
        case .imageQuota:          return "imageQuota"
        case .proGated(let n):     return "proGated:\(n)"
        case .modelGated(let n):   return "modelGated:\(n)"
        case .manualUpgrade:       return "manualUpgrade"
        }
    }

    var headline: String {
        #if REGION_CN
        switch self {
        case .smartAssistantQuota: return "今日免费聊天已用完"
        case .companionQuota:      return "今日免费对话已用完"
        case .imageQuota:          return "今日免费生图已用完"
        case .proGated(let name):  return "\(name) · Pro 专属"
        case .modelGated(let name):return "\(name) · Pro 模型"
        case .manualUpgrade:       return "升级 Velora"
        }
        #else
        switch self {
        case .smartAssistantQuota: return "Daily free chats used up"
        case .companionQuota:      return "Daily free companion chats used up"
        case .imageQuota:          return "Daily free image quota used up"
        case .proGated(let name):  return "\(name) · Pro feature"
        case .modelGated(let name):return "\(name) · Pro model"
        case .manualUpgrade:       return "Upgrade Velora"
        }
        #endif
    }

    var subhead: String {
        #if REGION_CN
        switch self {
        case .smartAssistantQuota: return "升级 Pro 解锁无限文字聊天 + 60 张生图/月"
        case .companionQuota:      return "升级 Pro，解锁完整陪伴聊天"
        case .imageQuota:          return "升级 Pro 每月 60 张生图"
        case .proGated, .modelGated: return "升级 Pro，解锁超清生图、10 秒视频和更多月度额度"
        case .manualUpgrade:       return "选一个适合你的方案"
        }
        #else
        switch self {
        case .smartAssistantQuota: return "Pro unlocks unlimited chat + 60 images/month"
        case .companionQuota:      return "Pro unlocks full companion chat"
        case .imageQuota:          return "Pro gives you 60 images per month"
        case .proGated, .modelGated: return "Pro unlocks the strongest model, HD images, video"
        case .manualUpgrade:       return "Pick a plan that fits you"
        }
        #endif
    }

    /// Velora has one paid subscription tier: Pro.
    var recommendedTier: Tier {
        switch self {
        case .smartAssistantQuota, .companionQuota, .imageQuota, .manualUpgrade,
             .proGated, .modelGated:
            return .pro
        }
    }
}
