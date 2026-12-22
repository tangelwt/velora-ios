import Foundation
import ChatXCore

struct FlagshipScript {
    let title: String
    let invitation: String
    let hook: String
    let signature: String
    let echoPublic: String
    let echoPrivate: String
}

extension FlagshipRole {
    var screenID: String { self == .vivienne ? "vivienne217" : storyID }

    var script: FlagshipScript {
        switch self {
        case .sua:
            FlagshipScript(
                title: String(localized: "2:17 A.M. · Half a Beat"),
                invitation: String(localized: "“I found my lucky hairpin in the washing machine. Still works. Watch the encore.”"),
                hook: String(localized: "Quick. My stylist’s out of the room. Silver star or the crooked hairpin I wore at my first audition?"),
                signature: String(localized: "The cameras can have the chorus. I’m keeping half a beat."),
                echoPublic: String(localized: "I touched the pin three times. Hear that little space before the chorus? You can breathe there."),
                echoPrivate: String(localized: "I’m back on the stairs. Socks on, cameras off. I left you half a beat.")
            )
        case .odette:
            FlagshipScript(
                title: String(localized: "The Last Minute"),
                invitation: String(localized: "“I locked up the gym. There’s one minute left on my watch and I want you to take it.”"),
                hook: String(localized: "I caught you looking at the clock. Be honest. Are you counting down to the last set, or to when I sit beside you?"),
                signature: String(localized: "I know when to push. I’m learning when to pause."),
                echoPublic: String(localized: "The clock’s stopped. This minute is yours."),
                echoPrivate: String(localized: "The clock’s stopped. This minute is yours.")
            )
        case .vivienne:
            FlagshipScript(
                title: String(localized: "The 2:17 A.M. Message"),
                invitation: String(localized: "“I poured a second glass. I left the light on for you.”"),
                hook: String(localized: "I’ve got two glasses out and one question. Do you want the answer I give the whole bar, or the one I’d give you after closing?"),
                signature: String(localized: "I pour the second glass when I’m ready to tell the truth."),
                echoPublic: String(localized: "I poured your second glass. Tap, tap, tap. Take a breath. Your seat’s still here."),
                echoPrivate: String(localized: "I poured your second glass. Tap, tap, tap. Take a breath. Your seat’s still here.")
            )
        }
    }

    func reply(to echo: SharedStory.Echo, meaning: String, branch: SharedStory.Branch?) -> String {
        if echo == .callback {
            return branch == .duringService ? script.echoPublic : script.echoPrivate
        }
        switch self {
        case .sua: return String(localized: "I left half a beat. “\(meaning).” You came in right on time.")
        case .odette: return String(localized: "Two taps back. “\(meaning).” I’m letting you hold the watch.")
        case .vivienne: return String(localized: "Three taps, right back at you. “\(meaning).” I remember. Same seat?")
        }
    }
}
