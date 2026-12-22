import Foundation
import ChatXCore

struct FlagshipScript {
    let title: String
    let invitation: String
    let hook: String
    let signature: String
    let callback: String
}

extension FlagshipRole {
    var screenID: String { self == .vivienne ? "vivienne217" : storyID }

    private static let acts = FlagshipRole.allCases.compactMap { try? StorySpaceAct.load(for: $0) }
    var spaceAct: StorySpaceAct? { Self.acts.first { $0.storyID == storyID } }

    var script: FlagshipScript {
        let zh = Locale.current.language.languageCode?.identifier == "zh"
        let act = spaceAct
        let title = switch self {
        case .sua: String(localized: "home.sua.title", defaultValue: "The Last Song in the Practice Room")
        case .vivienne: String(localized: "2:17 A.M.")
        case .odette: String(localized: "The Last Minute")
        }
        return FlagshipScript(
            title: title,
            invitation: act?.invitation.text(chinese: zh) ?? title,
            hook: act?.hook.text(chinese: zh) ?? title,
            signature: act?.signature.text(chinese: zh) ?? title,
            callback: act?.callback.text(chinese: zh) ?? title
        )
    }

    func reply(to echo: SharedStory.Echo, meaning: String, branch: SharedStory.Branch?) -> String {
        if echo == .callback { return script.callback }
        switch self {
        case .sua:
            return Locale.current.language.languageCode?.identifier == "zh"
                ? "我敲了三下发夹。「\(meaning)」你听见了吗？"
                : "Three taps on my hairpin. “\(meaning)” Did you hear me?"
        case .odette: return String(localized: "Two taps back. “\(meaning).” I’m letting you hold the watch.")
        case .vivienne: return String(localized: "Three taps, right back at you. “\(meaning).” I remember. Same seat?")
        }
    }
}
