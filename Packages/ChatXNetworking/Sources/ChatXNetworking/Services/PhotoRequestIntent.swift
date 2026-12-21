import Foundation

/// A narrow, current-turn gate for companion photo generation.
///
/// The model may describe a photo with a `[photo: ...]` tag, but that tag is
/// acted on only when the user's latest message explicitly asks to see the
/// companion (or their immediate surroundings). Older requests in the chat
/// history must never keep photo generation enabled for later turns.
public enum PhotoRequestIntent {
    public static func isExplicitRequest(_ text: String) -> Bool {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return false }
        guard !negativePatterns.contains(where: { normalized.matches($0) }) else { return false }
        return positivePatterns.contains(where: { normalized.matches($0) })
    }

    private static let negativePatterns = [
        #"(?:不要|[别別]|不用|无需|不想|[别別]再)[^。！？\n]{0,16}(?:[发發]|[发發]送|[给給]我看|照片|相片|[图圖]片|自拍|看你|看妳)"#,
        #"\b(?:don'?t|do not|never|stop|no need to)\b[^\n.!?]{0,24}\b(?:send|show|share|take|give|photo|picture|pic|selfie|image)\b"#,
        #"\b(?:no|not)\s+(?:more\s+)?(?:photos?|pictures?|pics?|selfies?|images?)\b"#,
        #"(?:사진|셀카|이미지|모습)[^\n.!?]{0,16}(?:보내지|보여주지|필요\s*없|싫)"#,
        #"(?:写真|画像|自撮り|姿)[^\n。！？]{0,16}(?:送らない|見せない|いらない|不要)"#,
        #"\b(?:no|nunca)\b[^\n.!?]{0,20}\b(?:envíes|mandes|muestres|foto|imagen|selfie)\b"#,
        #"\b(?:não|nao|nunca|para\s+de)\b[^\n.!?]{0,20}\b(?:manda|mande|envia|envie|mostra|mostre|foto|imagem|selfie)\b"#
    ]

    private static let positivePatterns = [
        // Chinese: an explicit request for a photo or to see the companion
        // at a particular time, in an outfit, or in a scene.
        #"(?:[发發]|[发發]送|[传傳]|[传傳][给給]|[给給]我|[来來]|拍)(?:我|[给給]我)?(?:一[张張]|[张張]|一幅|[个個])?[^。！？\n]{0,18}(?:照片|相片|[图圖]片|自拍)"#,
        #"(?:照片|相片|[图圖]片|自拍)[^。！？\n]{0,12}(?:[发發]|[发發]送|[传傳]|[给給]|[来來]|拍|看看|看一下)"#,
        #"(?:想看|想看看|要看|让我看|让我看看|[给給]我看|[给給]我看看|看一下|看下|看看)[^。！？\n]{0,10}(?:你|妳)[^。！？\n]{0,20}(?:[样樣]子|模[样樣]|[长長]什[么麼][样樣]|造型|穿搭|打扮|衣服|在做什[么麼]|房[间間]|周围|[风風]景)"#,
        #"(?:想看|想看看|要看|让我看|让我看看|[给給]我看|[给給]我看看|看一下|看下|看看)[^。！？\n]{0,8}(?:你|妳)(?:[呢吗嘛呀啊吧]?[！!。.]?)$"#,
        #"(?:你|妳)[^。！？\n]{0,16}(?:照片|相片|[图圖]片|自拍)[^。！？\n]{0,10}(?:[给給]我|[发發][来來]|[发發][给給]我|看看|看一下)"#,

        // "我要看看你的照片" and "我想見見你" both read as photo requests to a
        // person but missed every pattern: the first puts 照片 after 你的 so the
        // 想看…你 rule never reaches it, and the second uses 見 rather than 看
        // (owner report 2026-07-28).
        #"(?:想|要|让我|讓我|给我|給我)?[^。！？\n]{0,4}(?:看看|看一下|瞧瞧|見見|见见)[^。！？\n]{0,6}(?:你|妳)"#,
        #"(?:想|要)[^。！？\n]{0,4}(?:見|见)(?:見|见)?[^。！？\n]{0,4}(?:你|妳)"#,
        // "你的照片" alone is not a request: "昨天看了你的照片，挺好看的"
        // is a past-tense statement and must not spend Energy (owner
        // report 2026-12-21). Require request context around it.
        #"(?:想看|想看看|要看|看看|看一下|让我看|讓我看|[发發]|[给給]我)[^。！？\n]{0,10}(?:你|妳)的[^。！？\n]{0,6}(?:照片|相片|[图圖]片|自拍|樣子|样子|模樣|模样)"#,
        #"(?:你|妳)的[^。！？\n]{0,6}(?:照片|相片|[图圖]片|自拍)[^。！？\n]{0,10}(?:[给給]我|[发發][来來]|[发發][给給]我|看看|看一下|呢|吗|嗎)"#,

        // Follow-ups and rephrasings that the original list missed, which is
        // why three requests in four silently produced nothing (owner report
        // 2026-07-28). "再来一张" never mentions 照片 at all, and none of the
        // patterns above cover asking for a different pose, outfit or framing.
        #"(?:再|又|多)(?:[来來]|[发發]|[给給]|拍|整)(?:我)?(?:一)?(?:[张張]|[个個]|幅|[来來])"#,
        #"(?:[换換]|再)(?:[个個]|一[个個]|种|身|件)?[^。！？\n]{0,8}(?:姿[势勢]|角度|表情|衣服|裙子|造型|打扮|[发發]型|[风風]格|背景|场景)"#,
        #"(?:重拍|再拍|重新拍|拍一[张張]|拍[张張]|拍[个個]|自拍一[张張]|[来來][张張]|[来來]一[张張])"#,
        // Framing words alone are not a request: "全身都酸，今天累坏了"
        // must not trigger (owner report 2026-12-21). Require a photo
        // noun ("全身照") or an explicit request verb ("拍张全身的").
        #"(?:全身|半身|近[点點]|近一[点點]|[远遠][点點]|[远遠]一[点點]|特写|特寫|正面|侧面|側面|背面)(?:的)?(?:照|[图圖]|照片|相片|自拍)"#,
        #"(?:[发發]|拍|[来來]|[给給]我|想看|看看|看一下)[^。！？\n]{0,8}(?:全身|半身|特写|特寫|正面|侧面|側面|背面)"#,

        #"(?:你|妳)[^。！？\n]{0,6}(?:[长長]什[么麼][样樣]|[长長]啥[样樣]|什[么麼][样樣]子|啥[样樣]子)"#,

        // Same gaps in English: another one, different pose, closer, retake.
        #"\b(?:another|one\s+more|again|different)\s+(?:one|photo|picture|pic|selfie|shot|angle|pose)\b"#,
        #"\b(?:send|show|take)\s+(?:me\s+)?(?:another|one\s+more|again)\b"#,
        #"\b(?:change|switch)\s+(?:your\s+)?(?:pose|outfit|clothes|angle|hair|background)\b"#,
        #"\b(?:full[\s-]?body|close[\s-]?up|wider|zoom\s+(?:in|out)|from\s+(?:the\s+)?(?:side|back|front))\b"#,
        #"\b(?:re-?take|re-?do|try\s+again)\b"#,
        #"\b(?:how|what)\s+do\s+(?:you|u)\s+look\b"#,

        // English.
        #"\b(?:send|show|share|take|give)\s+(?:me\s+)?(?:a\s+|another\s+|some\s+)?(?:photo|picture|pic|selfie|snapshot|image)\b"#,
        // Non-native phrasing (owner 2026-12-20): users worldwide write
        // "give me your photos babe" — possessive, plurals, missing
        // articles, please/pls, and loose word order must all hit.
        // Over-triggering is safe: backend sanitisation is the backstop.
        #"\b(?:send|show|share|take|give|drop|post)\b[^\n.!?]{0,24}\b(?:photos?|pictures?|pics?|selfies?|snapshots?|images?)\b"#,
        #"\b(?:photos?|pictures?|pics?|selfies?|images?)\b[^\n.!?]{0,20}\b(?:please|pls|plz|babe|baby|now)\b"#,
        #"\b(?:your|ur)\s+(?:photos?|pictures?|pics?|selfies?|images?)\b"#,
        #"\b(?:want|wanna|need|would\s+like)\b[^\n.!?]{0,16}\b(?:photos?|pictures?|pics?|selfies?|images?)\b"#,
        #"\b(?:photo|picture|pic|selfie|image)\s+of\s+(?:you|yourself|u)\b"#,
        #"\b(?:show|let)\s+me\s+(?:see\s+)?(?:you|what\s+you\s+(?:look|looked)\s+like|your\s+(?:face|look|outfit|room|surroundings))\b"#,
        #"\b(?:i\s+)?(?:want|wanna|would\s+like|need)\s+to\s+see\s+(?:you|what\s+you\s+(?:look|looked)\s+like|your\s+(?:face|look|outfit|room|surroundings))\b"#,
        #"\b(?:can|could|may)\s+i\s+see\s+(?:you|what\s+you\s+(?:look|looked)\s+like|your\s+(?:face|look|outfit|room|surroundings))\b"#,

        // Korean and Japanese.
        #"(?:사진|셀카|이미지|모습)[^\n.!?]{0,20}(?:보내|보여|찍어|보고\s*싶|볼래|줘)"#,
        #"(?:보내|보여|찍어|보고\s*싶|볼래)[^\n.!?]{0,20}(?:사진|셀카|이미지|모습|얼굴|옷)"#,
        #"(?:写真|画像|自撮り|姿|格好|服[装裝])[^\n。！？]{0,20}(?:見せ|送って|撮って|見たい)"#,
        #"(?:見せ|送って|撮って|見たい)[^\n。！？]{0,20}(?:写真|画像|自撮り|姿|格好|服[装裝])"#,

        // Spanish, French, and German.
        #"\b(?:envía|envíame|manda|mándame|muéstrame|enséñame|toma|comparte)\b[^\n.!?]{0,24}\b(?:foto|imagen|selfie)\b"#,
        #"\b(?:quiero|quisiera)\s+ver(?:te|\s+cómo\s+te\s+ves|\s+tu\s+(?:cara|look|ropa|habitación))\b"#,
        // Portuguese (pt-BR is a shipping language; French and German were
        // covered here but are not — the app ships en, es, ja, ko, pt-BR and
        // zh-Hant, so a Brazilian user asking for a photo matched nothing).
        #"\b(?:manda|mande|envia|envie|mostra|mostre|tira|tire|me\s+manda)\b[^\n.!?]{0,24}\b(?:foto|imagem|selfie|retrato)\b"#,
        #"\b(?:quero|queria|gostaria\s+de)\s+(?:te\s+)?ver(?:\s+(?:você|vc|sua\s+(?:cara|roupa|quarto)))?\b"#,
        #"\b(?:mais\s+uma|outra|de\s+novo)\s*(?:foto|imagem|selfie)?\b"#,
        #"\b(?:corpo\s+(?:inteiro|todo)|close|de\s+longe|de\s+perto|muda\s+a\s+pose)\b"#
    ]
}

private extension String {
    func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
