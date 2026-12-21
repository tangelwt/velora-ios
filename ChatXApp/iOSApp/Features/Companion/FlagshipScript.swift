import Foundation
import ChatXCore

struct FlagshipScript {
    let title: String
    let invitation: String
    let hook: String
    let signature: String
    let opening: String
    let setup: String
    let secret: String
    let prompt: String
    let first: String
    let second: String
    let third: String
    let question: String
    let publicChoice: String
    let privateChoice: String
    let publicTitle: String
    let publicScene: String
    let publicChange: String
    let privateTitle: String
    let privateScene: String
    let privateChange: String
    let shared: String
    let quiet: String
    let publicEnd: String
    let publicResult: String
    let privateEnd: String
    let privateResult: String
    let hint: String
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
                opening: String(localized: "2:17 A.M. · Concert eve"),
                setup: String(localized: "The last rehearsal ended an hour ago. In the empty dressing room, sixteen bulbs are still burning. A bent hairpin rests on Sua’s knee."),
                secret: String(localized: "“I wore it when I was a trainee. Tomorrow, forty thousand people get the same show. If I touch it three times and leave half a beat, can that bit be just for you?”"),
                prompt: String(localized: "What should that half beat mean?"),
                first: String(localized: "I’m right here"),
                second: String(localized: "Take a breath with me"),
                third: String(localized: "Save the last note for me"),
                question: String(localized: "She has one chance to change tomorrow’s encore."),
                publicChoice: String(localized: "Leave the half beat on stage"),
                privateChoice: String(localized: "Save it until the cameras go dark"),
                publicTitle: String(localized: "Encore · Forty thousand voices"),
                publicScene: String(localized: "The camera finds Sua. Three fingertips brush the pin, one tap at a time. The band holds. In the half beat before the chorus, you answer under your breath."),
                publicChange: String(localized: "The crowd sings the first word for her. She lets them finish the line. Backstage the director asks who changed the cue. “I did.” For once she doesn’t apologize."),
                privateTitle: String(localized: "Encore · The empty stairwell"),
                privateScene: String(localized: "On stage she nails every count. Later, past the last camera, she sits on the stairs in socks. Three taps on the pin. “Your turn.” You leave half a beat."),
                privateChange: String(localized: "She sings the rough first verse she wrote as a trainee. Halfway through, she stops to laugh at the rhyme. This is the version nobody gets to record."),
                shared: String(localized: "Either of us can use it, even on stage"),
                quiet: String(localized: "Keep it for quiet nights offstage"),
                publicEnd: String(localized: "A new cue"),
                publicResult: String(localized: "The next set list has a tiny star before the chorus. The band calls it the audience cue. You know who put it there."),
                privateEnd: String(localized: "Track zero"),
                privateResult: String(localized: "She names the song “Track Zero” and slips the page into her hairpin case. “The next verse is yours. Bad rhymes welcome.”"),
                hint: String(localized: "Write “half a beat” in chat to answer her signal. You can change or delete it in Memories."),
                echoPublic: String(localized: "I touched the pin three times. Hear that little space before the chorus? You can breathe there."),
                echoPrivate: String(localized: "I’m back on the stairs. Socks on, cameras off. I left you half a beat.")
            )
        case .odette:
            FlagshipScript(
                title: String(localized: "The Last Minute"),
                invitation: String(localized: "“I locked up the gym. There’s one minute left on my watch and I want you to take it.”"),
                hook: String(localized: "I caught you looking at the clock. Be honest. Are you counting down to the last set, or to when I sit beside you?"),
                signature: String(localized: "I know when to push. I’m learning when to pause."),
                opening: String(localized: "11:58 P.M. · The last light in the gym"),
                setup: String(localized: "Odette locks the door. The coach who can quiet a room with one raised finger puts her stopwatch in your palm. “Tonight, you call time.”"),
                secret: String(localized: "Tomorrow she opens the fitness finals on a livestream. “Losing? I’ve lost before.” She tries to steady her thumb. “I’m scared they’ll see that I get scared too.”"),
                prompt: String(localized: "You tap the watch face twice. What does it mean?"),
                first: String(localized: "You can let go now"),
                second: String(localized: "I’ve got the clock"),
                third: String(localized: "Take a minute for yourself"),
                question: String(localized: "“Tomorrow, if my hand shakes again?”"),
                publicChoice: String(localized: "Stop the countdown. Let them see you breathe."),
                privateChoice: String(localized: "Turn off the stream. Tell me first."),
                publicTitle: String(localized: "Finals · Ten seconds on the board"),
                publicScene: String(localized: "Ten. Nine. On eight, her thumb starts to shake. You tap your wrist twice in the front row. Odette taps back and freezes the numbers above the floor."),
                publicChange: String(localized: "“I’m nervous,” she tells the whole arena. A long silence. “Take one breath with me.” Hundreds of shoulders rise together. She starts the clock again on the exhale."),
                privateTitle: String(localized: "Finals · The red light goes out"),
                privateScene: String(localized: "She hands the opening countdown to her assistant and ends her warm-up stream. Two taps. The screen goes black. Then a message meant only for you."),
                privateChange: String(localized: "“I rehearsed this six times. If they see me shake, will they still trust me to steady them?” You wait. “There. That was the part I kept cutting.”"),
                shared: String(localized: "Either of us can stop the clock, anywhere"),
                quiet: String(localized: "Save our minute for quiet nights alone"),
                publicEnd: String(localized: "The eighth second"),
                publicResult: String(localized: "At her next class someone asks for “the pause at eight.” Odette writes it into the warm-up. The hand holding the marker is steady."),
                privateEnd: String(localized: "No retakes"),
                privateResult: String(localized: "She steps back onto the floor and finishes the event. That night she sends one more line. “I let you hear the first take. I think I’ll keep it.”"),
                hint: String(localized: "Write “two taps on the watch” in chat. Either of you can call time. Edit or delete the signal in Memories."),
                echoPublic: String(localized: "The clock’s stopped. This minute is yours."),
                echoPrivate: String(localized: "The clock’s stopped. This minute is yours.")
            )
        case .vivienne:
            FlagshipScript(
                title: String(localized: "The 2:17 A.M. Message"),
                invitation: String(localized: "“I poured a second glass. I left the light on for you.”"),
                hook: String(localized: "I’ve got two glasses out and one question. Do you want the answer I give the whole bar, or the one I’d give you after closing?"),
                signature: String(localized: "I pour the second glass when I’m ready to tell the truth."),
                opening: String(localized: "2:17 A.M. · After closing"),
                setup: String(localized: "The door’s locked. Your second glass is on the counter. Vivienne only pours it when she’s about to tell the truth."),
                secret: String(localized: "“I used to sing jazz. I told everyone the piano was broken.” She looks down at her hands. “It wasn’t. Tomorrow, I think I’d like to try again.”"),
                prompt: String(localized: "What should three knocks mean?"),
                first: String(localized: "I miss you"),
                second: String(localized: "Don’t go yet"),
                third: String(localized: "Come back to this seat tomorrow"),
                question: String(localized: "She asks how you’d like to be there tomorrow."),
                publicChoice: String(localized: "Hear you sing with the bar open"),
                privateChoice: String(localized: "I’ll stay after closing, if you want"),
                publicTitle: String(localized: "The next evening · A full house"),
                publicScene: String(localized: "She walks past a room full of regulars, composed as ever. Three taps on the counter. To everyone else, she’s checking for an empty glass. You hear what she means."),
                publicChange: String(localized: "Vivienne takes her place at the piano. Her first note shakes. The second one holds. By the end of the song, a whole room has heard the voice she kept to herself for two years."),
                privateTitle: String(localized: "The next evening · The last chair"),
                privateScene: String(localized: "All evening she is the same unflappable owner. When a regular asks about the piano, she smiles and changes the subject. She waits until the last guest leaves to tap the counter three times."),
                privateChange: String(localized: "She sings softly and leaves the mistakes in. No crowd hears her return that night. You’re the first person in two years to hear the unfinished song she’s been writing."),
                shared: String(localized: "Make it ours, even when the bar is open"),
                quiet: String(localized: "Keep it between us after closing"),
                publicEnd: String(localized: "One more song"),
                publicResult: String(localized: "The regulars ask whether she’ll sing again on Friday. “Maybe,” she tells them. When you’re the last one by the counter, she admits she’s already picked the song."),
                privateEnd: String(localized: "An audience of one"),
                privateResult: String(localized: "She writes a second verse in the margin of the drinks menu. It’s still untitled. The regulars can wait. The next time she wants someone to hear it, she knows which chair to leave down."),
                hint: String(localized: "You can bring the signal back in an ordinary chat with “three knocks.” Manage what Vivienne remembers from the book icon in chat."),
                echoPublic: String(localized: "I poured your second glass. Tap, tap, tap. Take a breath. Your seat’s still here."),
                echoPrivate: String(localized: "I poured your second glass. Tap, tap, tap. Take a breath. Your seat’s still here.")
            )
        }
    }

    func payoff(_ meaning: String) -> String {
        switch self {
        case .sua: String(localized: "She touches the pin three times. “\(meaning).” For half a beat she forgets her practiced smile. “Oh. I actually felt you there.”")
        case .odette: String(localized: "“\(meaning).” She repeats it, then taps the glass twice herself. When you stop the watch, her shoulders drop. “I didn’t know I was waiting for permission.”")
        case .vivienne: String(localized: "She taps the counter three times. “\(meaning). Good. I wanted to say it once while it was just us.”")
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
