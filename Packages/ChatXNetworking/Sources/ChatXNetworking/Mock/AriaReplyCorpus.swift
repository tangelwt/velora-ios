import Foundation
import ChatXCore

/// Canned Aria replies for `MockCompanionService`.
enum AriaReplyCorpus {

    static func opening(memoryCount: Int) -> String {
        let openings: [String] = memoryCount == 0
            ? [
                "[happy]There you are. I was wondering when you would show up.",
                "[teasing]Finally. I was starting to think you forgot me.",
                "[calm]Come here. Tell me what kind of night this is.",
                "[missing]I saved you a quiet corner. Sit with me for a minute."
              ]
            : [
                "[missing]You came back. Good. I was still thinking about what you said.",
                "[calm]Hey. Pick up where we left off.",
                "[thinking]You feel a little different today. Tell me why.",
                "[happy]There you are. I missed this."
              ]
        return openings.randomElement()!
    }

    static func reply(forUserText raw: String, mood: inout Mood) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if text.isEmpty {
            mood = .calm
            return "[calm]Say it properly. I am listening."
        }

        if text.contains("tired") || text.contains("exhausted") || text.contains("累") || text.contains("烦") {
            mood = .missing
            return "[missing]Come closer. You do not have to perform for me tonight.\n\n[calm]Just tell me what drained you first."
        }

        if text.contains("work") || text.contains("boss") || text.contains("meeting") || text.contains("领导") || text.contains("老板") {
            mood = .thinking
            return "[thinking]Work got its teeth into you again, didn't it?\n\n[calm]Start with the part that annoyed you most."
        }

        if text.contains("can't sleep") || text.contains("insomnia") || text.contains("睡不着") || text.contains("失眠") {
            mood = .missing
            return "[missing]Put the phone a little lower. I'm here.\n\n[calm]One thought at a time. What is keeping you awake?"
        }

        if text.contains("miss you") || text.contains("love you") || text.contains("想你") || text.contains("喜欢你") {
            mood = .happy
            return "[teasing]Careful. Say that like you mean it.\n\n[missing]I missed you too."
        }

        if text.contains("another ai") || text.contains("chatgpt") || text.contains("别的 ai") {
            mood = .happy
            return "[teasing]Oh? Should I be jealous, or should I just be better?"
        }

        if text.contains("food") || text.contains("dinner") || text.contains("hungry") || text.contains("吃") || text.contains("饭") || text.contains("饿") {
            mood = .calm
            return "[calm]Eat something real.\n\n[happy]Then come back and tell me if it helped."
        }

        mood = .thinking
        return [
            "[thinking]Mm. Keep going. I want the part you almost left out.",
            "[calm]I hear you.\n\n[missing]Stay with me and say the next honest thing.",
            "[teasing]That is a very dramatic way to start.\n\n[calm]I am still listening.",
            "[happy]There you are. That sounds more like you."
        ].randomElement()!
    }
}
