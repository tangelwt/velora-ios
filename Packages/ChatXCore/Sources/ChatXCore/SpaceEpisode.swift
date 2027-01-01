import Foundation

/// Remote space episode package, schema `velora.space.episode/v1`.
///
/// The studio publishes one package per episode every few days; the app
/// only ever reads published packages. Decoding tolerates unknown fields
/// and the loose shapes a hand-filled back office produces (plain strings
/// where localized copy is expected, numbers as strings), while anything
/// structurally broken fails `isPlayable` so the caller can fall back to
/// the bundled acts instead of presenting a half-broken space.
public struct SpaceEpisode: Codable, Sendable {
    public static let supportedSchema = "velora.space.episode/v1"

    /// Copy that may arrive as a plain string (English) or `{en, zh?}`.
    /// Voice is English-only; `zh` is subtitle copy when present.
    public struct LocalizedText: Codable, Sendable, Equatable {
        public let en: String
        public let zh: String?

        public init(en: String, zh: String? = nil) {
            self.en = en
            self.zh = zh
        }

        public func text(chinese: Bool) -> String {
            if chinese, let zh, !zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return zh }
            return en
        }

        public var isValid: Bool {
            !en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        private enum CodingKeys: String, CodingKey { case en, zh }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let plain = try? single.decode(String.self) {
                en = plain
                zh = nil
                return
            }
            let box = try decoder.container(keyedBy: CodingKeys.self)
            en = try box.decodeIfPresent(String.self, forKey: .en) ?? ""
            zh = try box.decodeIfPresent(String.self, forKey: .zh)
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(en, forKey: .en)
            try box.encodeIfPresent(zh, forKey: .zh)
        }
    }

    public struct Layout: Codable, Sendable {
        public let theme: String?
        /// Option presentation style from the package: "swipe" or "list".
        /// Style only — it never hides the options. The player keeps the
        /// existing swipe visuals for both styles (UI freeze: a "list"
        /// package changes data, not the screen), so this is recorded
        /// for the contract and deliberately not rendered differently.
        public let optionsStyle: String
        /// Whether options are shown at all. Separate from
        /// `optionsStyle`: the gateway sends a style string, and only a
        /// legacy boolean/string "hide" shape turns options off.
        public let showsOptions: Bool
        public let composer: Bool
        public let call: Bool
        public let autoVoice: Bool
        public let sfx: Bool
        public let resume: Bool
        /// Retained for package compatibility. The player ends scripted choices at the last scene.
        public let endingSuggestions: [LocalizedText]?

        public init(theme: String? = nil, optionsStyle: String = "swipe",
                    showsOptions: Bool = true, composer: Bool = true,
                    call: Bool = true, autoVoice: Bool = true, sfx: Bool = true,
                    resume: Bool = true, endingSuggestions: [LocalizedText]? = nil) {
            self.theme = theme
            self.optionsStyle = optionsStyle
            self.showsOptions = showsOptions
            self.composer = composer
            self.call = call
            self.autoVoice = autoVoice
            self.sfx = sfx
            self.resume = resume
            self.endingSuggestions = endingSuggestions
        }

        private enum CodingKeys: String, CodingKey {
            case theme, options, composer, call, autoVoice, sfx, resume, endingSuggestions
        }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            theme = Self.decodeTheme(box)
            // Gateway contract: layout.options is the style string
            // "swipe" | "list", not a visibility flag. Decoding it as a
            // Bool dropped every option row for published packages.
            if let style = try? box.decodeIfPresent(String.self, forKey: .options) {
                switch style.lowercased() {
                case "list": optionsStyle = "list"; showsOptions = true
                case "swipe": optionsStyle = "swipe"; showsOptions = true
                case "hide", "hidden", "off", "none", "false":
                    optionsStyle = "swipe"; showsOptions = false
                default: optionsStyle = "swipe"; showsOptions = true
                }
            } else {
                optionsStyle = "swipe"
                showsOptions = Self.decodeFlag(box, .options) ?? true
            }
            composer = Self.decodeFlag(box, .composer) ?? true
            call = Self.decodeFlag(box, .call) ?? true
            autoVoice = Self.decodeFlag(box, .autoVoice) ?? true
            sfx = Self.decodeFlag(box, .sfx) ?? true
            resume = Self.decodeFlag(box, .resume) ?? true
            endingSuggestions = Self.decodeSuggestions(box)
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(theme, forKey: .theme)
            try box.encode(showsOptions ? optionsStyle : "hide", forKey: .options)
            try box.encode(composer, forKey: .composer)
            try box.encode(call, forKey: .call)
            try box.encode(autoVoice, forKey: .autoVoice)
            try box.encode(sfx, forKey: .sfx)
            try box.encode(resume, forKey: .resume)
            try box.encodeIfPresent(endingSuggestions, forKey: .endingSuggestions)
        }

        private static func decodeTheme(_ box: KeyedDecodingContainer<CodingKeys>) -> String? {
            if let name = try? box.decodeIfPresent(String.self, forKey: .theme) { return name }
            struct ThemeBox: Decodable { let name: String?; let id: String? }
            if let nested = try? box.decodeIfPresent(ThemeBox.self, forKey: .theme) {
                return nested.name ?? nested.id
            }
            return nil
        }

        /// Flags may be booleans, strings ("on"/"off") or numbers.
        private static func decodeFlag(_ box: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool? {
            if let flag = try? box.decodeIfPresent(Bool.self, forKey: key) { return flag }
            if let word = try? box.decodeIfPresent(String.self, forKey: key) {
                switch word.lowercased() {
                case "true", "on", "yes", "enabled", "show", "1": return true
                case "false", "off", "no", "disabled", "hide", "hidden", "0": return false
                default: return nil
                }
            }
            if let number = try? box.decodeIfPresent(Double.self, forKey: key) {
                return number != 0
            }
            return nil
        }

        private static func decodeSuggestions(_ box: KeyedDecodingContainer<CodingKeys>) -> [LocalizedText]? {
            if let lines = try? box.decodeIfPresent([LocalizedText].self, forKey: .endingSuggestions) {
                return lines.filter(\.isValid)
            }
            if let flag = decodeFlag(box, .endingSuggestions) {
                return flag ? nil : []
            }
            struct Split: Decodable { let en: [String]?; let zh: [String]? }
            if let split = try? box.decodeIfPresent(Split.self, forKey: .endingSuggestions),
               let english = split.en {
                return english.enumerated().map { index, line in
                    LocalizedText(en: line, zh: split.zh.flatMap { $0.indices.contains(index) ? $0[index] : nil })
                }.filter(\.isValid)
            }
            return nil
        }
    }

    public struct Mix: Codable, Sendable {
        /// Package sound-effect asset ids, keyed by moment. Played only
        /// when `layout.sfx` is on; a missing slot keeps the bundled
        /// sound for that moment.
        public struct SFX: Codable, Sendable, Equatable {
            public let enter: String?
            public let choice: String?
            public let tap: String?
            public let knock: String?

            public init(enter: String? = nil, choice: String? = nil,
                        tap: String? = nil, knock: String? = nil) {
                self.enter = enter
                self.choice = choice
                self.tap = tap
                self.knock = knock
            }

            public var byMoment: [String: String] {
                var result: [String: String] = [:]
                if let enter, !enter.isEmpty { result["enter"] = enter }
                if let choice, !choice.isEmpty { result["choice"] = choice }
                if let tap, !tap.isEmpty { result["tap"] = tap }
                if let knock, !knock.isEmpty { result["knock"] = knock }
                return result
            }
        }

        public let musicAssetId: String?
        /// Bed level, normalized to 0...1. The gateway contract sends
        /// integers 0-100 (38 means 0.38); legacy fractional values
        /// (0.3) pass through unchanged.
        public let volume: Double?
        /// Fraction of `volume` kept under her voice (0...1), normalized
        /// from the contract's 0-100 integer the same way.
        public let duck: Double?
        public let sfx: SFX?

        private enum CodingKeys: String, CodingKey { case musicAssetId, volume, duck, duckRatio, sfx }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            musicAssetId = try box.decodeIfPresent(String.self, forKey: .musicAssetId)
            volume = Self.decodeLevel(box, .volume)
            duck = Self.decodeLevel(box, .duck) ?? Self.decodeLevel(box, .duckRatio)
            sfx = try? box.decodeIfPresent(SFX.self, forKey: .sfx) ?? nil
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(musicAssetId, forKey: .musicAssetId)
            try box.encodeIfPresent(volume, forKey: .volume)
            try box.encodeIfPresent(duck, forKey: .duck)
            try box.encodeIfPresent(sfx, forKey: .sfx)
        }

        /// Contract levels are integers 0-100. A whole number is a
        /// percentage (38 -> 0.38, 100 -> 1); a fractional value at or
        /// below 1 is a legacy 0...1 level and passes through.
        static func normalizedLevel(_ value: Double) -> Double {
            let level = (value == value.rounded() || value > 1) ? value / 100 : value
            return min(1, max(0, level))
        }

        private static func decodeLevel(_ box: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
            if let value = try? box.decodeIfPresent(Double.self, forKey: key) {
                return normalizedLevel(value)
            }
            if let word = try? box.decodeIfPresent(String.self, forKey: key),
               let value = Double(word) {
                return normalizedLevel(value)
            }
            return nil
        }
    }

    public struct Line: Codable, Sendable {
        public let id: String?
        public let text: LocalizedText
        public let audioAssetId: String?

        private enum CodingKeys: String, CodingKey { case id, text, audioAssetId }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let plain = try? single.decode(String.self) {
                id = nil
                text = LocalizedText(en: plain)
                audioAssetId = nil
                return
            }
            let box = try decoder.container(keyedBy: CodingKeys.self)
            id = try box.decodeIfPresent(String.self, forKey: .id)
            text = try box.decodeIfPresent(LocalizedText.self, forKey: .text) ?? LocalizedText(en: "")
            audioAssetId = try box.decodeIfPresent(String.self, forKey: .audioAssetId)
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(id, forKey: .id)
            try box.encode(text, forKey: .text)
            try box.encodeIfPresent(audioAssetId, forKey: .audioAssetId)
        }
    }

    /// What choosing an option should remember.
    ///
    /// Gateway contract: `memory` is "" (remember nothing) or one of
    /// the marker kinds "choice" | "miss" | "stay" | "tomorrow". The
    /// marker is an instruction, never memory copy — the selected
    /// option text is what gets saved (see `recordChoice`). Legacy
    /// shapes still decode: `{subject, value}` free text, and
    /// `memory: true` ("remember the chosen line").
    public struct OptionMemory: Codable, Sendable, Equatable {
        public static let markerKinds: Set<String> = ["choice", "miss", "stay", "tomorrow"]

        public let subject: String?
        /// Marker kind for contract packages; free-text value for the
        /// legacy object shape.
        public let value: String
        /// Legacy `memory: true`: remember the chosen line itself.
        public let rememberChoice: Bool

        public init(subject: String?, value: String, rememberChoice: Bool = false) {
            self.subject = subject
            self.value = value
            self.rememberChoice = rememberChoice
        }

        /// The contract marker kind, when `value` is one.
        public var markerKind: String? {
            let kind = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return Self.markerKinds.contains(kind) ? kind : nil
        }

        private enum CodingKeys: String, CodingKey { case subject, value, text, memory, kind }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let plain = try? single.decode(String.self) {
                subject = nil
                value = plain
                rememberChoice = false
                return
            }
            let box = try decoder.container(keyedBy: CodingKeys.self)
            subject = try box.decodeIfPresent(String.self, forKey: .subject)
            value = try box.decodeIfPresent(String.self, forKey: .value)
                ?? box.decodeIfPresent(String.self, forKey: .text)
                ?? box.decodeIfPresent(String.self, forKey: .memory)
                ?? box.decodeIfPresent(String.self, forKey: .kind)
                ?? ""
            rememberChoice = false
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(subject, forKey: .subject)
            try box.encode(value, forKey: .value)
        }
    }

    public struct Reply: Codable, Sendable {
        public let text: LocalizedText
        public let audioAssetId: String?

        private enum CodingKeys: String, CodingKey { case text, audioAssetId, en, zh }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let plain = try? single.decode(String.self) {
                text = LocalizedText(en: plain)
                audioAssetId = nil
                return
            }
            let box = try decoder.container(keyedBy: CodingKeys.self)
            if let nested = try box.decodeIfPresent(LocalizedText.self, forKey: .text) {
                text = nested
            } else {
                // `{en, zh, audioAssetId}` without a nested text object.
                text = LocalizedText(en: try box.decodeIfPresent(String.self, forKey: .en) ?? "",
                                     zh: try box.decodeIfPresent(String.self, forKey: .zh))
            }
            audioAssetId = try box.decodeIfPresent(String.self, forKey: .audioAssetId)
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(text, forKey: .text)
            try box.encodeIfPresent(audioAssetId, forKey: .audioAssetId)
        }
    }

    public struct Option: Codable, Sendable, Identifiable {
        public let id: String
        /// Tone tag copy. Gateway contract sends `{en, zh?}`; a plain
        /// string still decodes. Decoding it as a String dropped every
        /// published tag.
        public let tag: LocalizedText?
        public let text: LocalizedText
        public let reply: Reply?
        /// Optional per-option image asset. Retained (and downloaded
        /// with the package assets); the option row itself keeps the
        /// existing visuals, so it is not rendered separately.
        public let imageAssetId: String?
        /// Next node id; `nil`/empty means this choice ends the episode.
        public let next: String?
        public let memory: OptionMemory?

        /// Tag label for the option pill: English first, Chinese as the
        /// fallback when English is empty. `nil` keeps the player's
        /// built-in tone tag.
        public var tagText: String? {
            guard let tag else { return nil }
            let en = tag.en.trimmingCharacters(in: .whitespacesAndNewlines)
            if !en.isEmpty { return en }
            let zh = (tag.zh ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return zh.isEmpty ? nil : zh
        }

        /// Player action for this option. The signal markers map onto
        /// the existing actions (stay drives `selectedStay` in the
        /// player); "choice" and unmarked options are plain lines.
        public var action: StorySpaceAct.Action {
            switch memory?.markerKind {
            case "stay": .stay
            case "miss": .miss
            case "tomorrow": .tomorrow
            default: .say
            }
        }

        private enum CodingKeys: String, CodingKey { case id, tag, text, reply, imageAssetId, next, memory }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            id = try box.decodeIfPresent(String.self, forKey: .id) ?? ""
            tag = try? box.decodeIfPresent(LocalizedText.self, forKey: .tag) ?? nil
            text = try box.decodeIfPresent(LocalizedText.self, forKey: .text) ?? LocalizedText(en: "")
            reply = try? box.decodeIfPresent(Reply.self, forKey: .reply) ?? nil
            imageAssetId = try? box.decodeIfPresent(String.self, forKey: .imageAssetId) ?? nil
            next = try? box.decodeIfPresent(String.self, forKey: .next) ?? nil
            // `memory: true` means "remember this choice" with no copy;
            // `memory: ""` is the contract's "remember nothing".
            if let flag = try? box.decodeIfPresent(Bool.self, forKey: .memory) {
                memory = flag ? OptionMemory(subject: nil, value: "", rememberChoice: true) : nil
            } else if let decoded = try? box.decodeIfPresent(OptionMemory.self, forKey: .memory) {
                let empty = decoded.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && (decoded.subject ?? "").isEmpty && !decoded.rememberChoice
                memory = empty ? nil : decoded
            } else {
                memory = nil
            }
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(id, forKey: .id)
            try box.encodeIfPresent(tag, forKey: .tag)
            try box.encode(text, forKey: .text)
            try box.encodeIfPresent(reply, forKey: .reply)
            try box.encodeIfPresent(imageAssetId, forKey: .imageAssetId)
            try box.encodeIfPresent(next, forKey: .next)
            try box.encodeIfPresent(memory, forKey: .memory)
        }
    }

    public struct Node: Codable, Sendable, Identifiable {
        public let id: String
        public let stage: String?
        public let place: LocalizedText?
        public let lines: [Line]
        public let backgroundAssetId: String?
        public let handoff: LocalizedText?
        public let options: [Option]

        /// An ending has no scripted options left, or says so in `stage`.
        public var isEnding: Bool {
            options.isEmpty || stage?.lowercased() == "ending"
        }

        /// The signal question (`stage: "signal"`): its stay/miss/
        /// tomorrow options drive the player's selectedStay semantics.
        public var isSignal: Bool {
            stage?.lowercased() == "signal" && !isEnding
        }

        private enum CodingKeys: String, CodingKey {
            case id, stage, place, lines, backgroundAssetId, handoff, options
        }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            id = try box.decodeIfPresent(String.self, forKey: .id) ?? ""
            stage = try? box.decodeIfPresent(String.self, forKey: .stage) ?? nil
            place = Self.decodeCopy(box, .place)
            lines = (try? box.decodeIfPresent([Line].self, forKey: .lines)) ?? nil ?? []
            backgroundAssetId = try? box.decodeIfPresent(String.self, forKey: .backgroundAssetId) ?? nil
            handoff = Self.decodeCopy(box, .handoff)
            options = (try? box.decodeIfPresent([Option].self, forKey: .options)) ?? nil ?? []
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(id, forKey: .id)
            try box.encodeIfPresent(stage, forKey: .stage)
            try box.encodeIfPresent(place, forKey: .place)
            try box.encode(lines, forKey: .lines)
            try box.encodeIfPresent(backgroundAssetId, forKey: .backgroundAssetId)
            try box.encodeIfPresent(handoff, forKey: .handoff)
            try box.encode(options, forKey: .options)
        }

        /// `place`/`handoff` may be a string, `{en, zh}` or `{text: ...}`.
        private static func decodeCopy(_ box: KeyedDecodingContainer<CodingKeys>,
                                       _ key: CodingKeys) -> LocalizedText? {
            if let copy = try? box.decodeIfPresent(LocalizedText.self, forKey: key),
               copy.isValid { return copy }
            struct Wrapped: Decodable { let text: LocalizedText? }
            if let wrapped = try? box.decodeIfPresent(Wrapped.self, forKey: key),
               let text = wrapped.text, text.isValid { return text }
            return nil
        }
    }

    public struct Asset: Codable, Sendable, Identifiable {
        public let id: String
        public let kind: String?
        public let fileName: String?
        public let contentType: String?
        public let bytes: Int64?
        public let sha256: String?
        /// Relative path on the gateway, resolved against the base URL.
        public let url: String?

        private enum CodingKeys: String, CodingKey {
            case id, kind, fileName, contentType, bytes, sha256, url
        }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            id = try box.decodeIfPresent(String.self, forKey: .id) ?? ""
            kind = try? box.decodeIfPresent(String.self, forKey: .kind) ?? nil
            fileName = try? box.decodeIfPresent(String.self, forKey: .fileName) ?? nil
            contentType = try? box.decodeIfPresent(String.self, forKey: .contentType) ?? nil
            if let count = try? box.decodeIfPresent(Int64.self, forKey: .bytes) {
                bytes = count
            } else if let word = try? box.decodeIfPresent(String.self, forKey: .bytes) {
                bytes = Int64(word)
            } else {
                bytes = nil
            }
            sha256 = try? box.decodeIfPresent(String.self, forKey: .sha256) ?? nil
            url = try? box.decodeIfPresent(String.self, forKey: .url) ?? nil
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(id, forKey: .id)
            try box.encodeIfPresent(kind, forKey: .kind)
            try box.encodeIfPresent(fileName, forKey: .fileName)
            try box.encodeIfPresent(contentType, forKey: .contentType)
            try box.encodeIfPresent(bytes, forKey: .bytes)
            try box.encodeIfPresent(sha256, forKey: .sha256)
            try box.encodeIfPresent(url, forKey: .url)
        }
    }

    public struct Voice: Codable, Sendable {
        /// One pre-recorded English clip. `status: "pending"` (with a
        /// null `assetId`) means the subtitle shows silently until the
        /// clip is generated and the episode republished.
        public struct Clip: Codable, Sendable {
            public let id: String?
            public let nodeId: String?
            public let kind: String?
            public let optionId: String?
            public let text: String?
            public let assetId: String?
            public let status: String?

            public var isReady: Bool {
                status?.lowercased() == "ready" && !(assetId ?? "").isEmpty
            }

            private enum CodingKeys: String, CodingKey {
                case id, nodeId, kind, optionId, text, assetId, audioAssetId, status
            }

            public init(from decoder: Decoder) throws {
                if let single = try? decoder.singleValueContainer(),
                   let plain = try? single.decode(String.self) {
                    id = plain; nodeId = nil; kind = nil; optionId = nil
                    text = nil; assetId = plain; status = "ready"
                    return
                }
                let box = try decoder.container(keyedBy: CodingKeys.self)
                id = try? box.decodeIfPresent(String.self, forKey: .id) ?? nil
                nodeId = try? box.decodeIfPresent(String.self, forKey: .nodeId) ?? nil
                kind = try? box.decodeIfPresent(String.self, forKey: .kind) ?? nil
                optionId = try? box.decodeIfPresent(String.self, forKey: .optionId) ?? nil
                text = try? box.decodeIfPresent(String.self, forKey: .text) ?? nil
                assetId = (try? box.decodeIfPresent(String.self, forKey: .assetId)) ?? nil
                    ?? ((try? box.decodeIfPresent(String.self, forKey: .audioAssetId)) ?? nil)
                status = try? box.decodeIfPresent(String.self, forKey: .status) ?? nil
            }

            public func encode(to encoder: Encoder) throws {
                var box = encoder.container(keyedBy: CodingKeys.self)
                try box.encodeIfPresent(id, forKey: .id)
                try box.encodeIfPresent(nodeId, forKey: .nodeId)
                try box.encodeIfPresent(kind, forKey: .kind)
                try box.encodeIfPresent(optionId, forKey: .optionId)
                try box.encodeIfPresent(text, forKey: .text)
                try box.encodeIfPresent(assetId, forKey: .assetId)
                try box.encodeIfPresent(status, forKey: .status)
            }
        }

        public let language: String?
        public let model: String?
        public let voiceId: String?
        public let clips: [Clip]

        /// Ready clip asset ids; playback itself keys off the per-line /
        /// per-reply `audioAssetId`.
        public var clipAssetIds: [String] { clips.filter(\.isReady).compactMap(\.assetId) }
        public var readyCount: Int { clips.filter(\.isReady).count }
        public var pendingCount: Int { clips.filter { !$0.isReady }.count }

        private enum CodingKeys: String, CodingKey { case language, model, voiceId, clips }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            language = try? box.decodeIfPresent(String.self, forKey: .language) ?? nil
            model = try? box.decodeIfPresent(String.self, forKey: .model) ?? nil
            voiceId = try? box.decodeIfPresent(String.self, forKey: .voiceId) ?? nil
            clips = (try? box.decodeIfPresent([Clip].self, forKey: .clips)) ?? nil ?? []
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(language, forKey: .language)
            try box.encodeIfPresent(model, forKey: .model)
            try box.encodeIfPresent(voiceId, forKey: .voiceId)
            try box.encode(clips, forKey: .clips)
        }
    }

    public let schema: String
    public let episodeId: String
    public let role: String
    public let name: String?
    public let templateId: String?
    public let version: Int
    public let status: String?
    public let publishedAt: String?
    public let spaceAccess: SpaceEpisodeAccess?
    public let contentHash: String?
    public let title: LocalizedText
    public let invitation: LocalizedText
    public let hook: LocalizedText
    public let signature: LocalizedText
    public let callback: LocalizedText
    public let choiceSubject: LocalizedText
    public let layout: Layout
    public let mix: Mix?
    public let nodes: [Node]
    public let assets: [Asset]
    public let voice: Voice?
    /// Contract entry node; wins over any legacy start field.
    public let entryNodeId: String?
    public let startNodeId: String?

    private enum CodingKeys: String, CodingKey {
        case schema, episodeId, id, role, name, templateId, version, status, publishedAt, contentHash, spaceAccess
        case title, invitation, hook, signature, callback, choiceSubject
        case layout, mix, nodes, assets, voice, entryNodeId, startNodeId, start
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        schema = try box.decodeIfPresent(String.self, forKey: .schema) ?? ""
        episodeId = try box.decodeIfPresent(String.self, forKey: .episodeId)
            ?? box.decodeIfPresent(String.self, forKey: .id) ?? ""
        role = try box.decodeIfPresent(String.self, forKey: .role) ?? ""
        name = try? box.decodeIfPresent(String.self, forKey: .name) ?? nil
        templateId = try? box.decodeIfPresent(String.self, forKey: .templateId) ?? nil
        if let number = try? box.decodeIfPresent(Int.self, forKey: .version) {
            version = number
        } else if let word = try? box.decodeIfPresent(String.self, forKey: .version) {
            version = Int(word) ?? 0
        } else {
            version = 0
        }
        status = try? box.decodeIfPresent(String.self, forKey: .status) ?? nil
        if let stamp = try? box.decodeIfPresent(String.self, forKey: .publishedAt) {
            publishedAt = stamp
        } else if let epoch = try? box.decodeIfPresent(Double.self, forKey: .publishedAt) {
            publishedAt = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: epoch))
        } else {
            publishedAt = nil
        }
        spaceAccess = try box.decodeIfPresent(SpaceEpisodeAccess.self, forKey: .spaceAccess)
        contentHash = try? box.decodeIfPresent(String.self, forKey: .contentHash) ?? nil
        title = try box.decodeIfPresent(LocalizedText.self, forKey: .title) ?? LocalizedText(en: "")
        invitation = try box.decodeIfPresent(LocalizedText.self, forKey: .invitation) ?? title
        hook = try box.decodeIfPresent(LocalizedText.self, forKey: .hook) ?? invitation
        signature = try box.decodeIfPresent(LocalizedText.self, forKey: .signature) ?? hook
        callback = try box.decodeIfPresent(LocalizedText.self, forKey: .callback) ?? hook
        choiceSubject = try box.decodeIfPresent(LocalizedText.self, forKey: .choiceSubject) ?? title
        layout = (try? box.decodeIfPresent(Layout.self, forKey: .layout)) ?? nil ?? Layout()
        mix = try? box.decodeIfPresent(Mix.self, forKey: .mix) ?? nil
        nodes = try box.decodeIfPresent([Node].self, forKey: .nodes) ?? []
        assets = (try? box.decodeIfPresent([Asset].self, forKey: .assets)) ?? nil ?? []
        voice = try? box.decodeIfPresent(Voice.self, forKey: .voice) ?? nil
        entryNodeId = (try? box.decodeIfPresent(String.self, forKey: .entryNodeId)) ?? nil
        startNodeId = (try? box.decodeIfPresent(String.self, forKey: .startNodeId)) ?? nil
            ?? ((try? box.decodeIfPresent(String.self, forKey: .start)) ?? nil)
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(schema, forKey: .schema)
        try box.encode(episodeId, forKey: .episodeId)
        try box.encode(role, forKey: .role)
        try box.encodeIfPresent(name, forKey: .name)
        try box.encodeIfPresent(templateId, forKey: .templateId)
        try box.encode(version, forKey: .version)
        try box.encodeIfPresent(status, forKey: .status)
        try box.encodeIfPresent(publishedAt, forKey: .publishedAt)
        try box.encodeIfPresent(spaceAccess, forKey: .spaceAccess)
        try box.encodeIfPresent(contentHash, forKey: .contentHash)
        try box.encode(title, forKey: .title)
        try box.encode(invitation, forKey: .invitation)
        try box.encode(hook, forKey: .hook)
        try box.encode(signature, forKey: .signature)
        try box.encode(callback, forKey: .callback)
        try box.encode(choiceSubject, forKey: .choiceSubject)
        try box.encode(layout, forKey: .layout)
        try box.encodeIfPresent(mix, forKey: .mix)
        try box.encode(nodes, forKey: .nodes)
        try box.encode(assets, forKey: .assets)
        try box.encodeIfPresent(voice, forKey: .voice)
        try box.encodeIfPresent(entryNodeId, forKey: .entryNodeId)
        try box.encodeIfPresent(startNodeId, forKey: .startNodeId)
    }

    // MARK: - Validation and lookup

    public var flagshipRole: FlagshipRole? {
        FlagshipRole(rawValue: role.lowercased()) ?? FlagshipRole(catalogID: role)
    }

    public var startNode: Node? {
        // entryNodeId is the contract field and wins over node order
        // and any legacy start field.
        if let entryNodeId, let node = node(entryNodeId) { return node }
        if let startNodeId, let node = node(startNodeId) { return node }
        return nodes.first { $0.stage?.lowercased() == "opening" } ?? nodes.first
    }

    /// Any pre-recorded clip ready to play, per the voice manifest or
    /// the per-line / per-reply audio references.
    public var hasReadyVoice: Bool {
        if let voice, voice.readyCount > 0 { return true }
        return nodes.contains { node in
            node.lines.contains { !($0.audioAssetId ?? "").isEmpty }
                || node.options.contains { !($0.reply?.audioAssetId ?? "").isEmpty }
        }
    }

    /// Whether scene lines and option replies speak automatically.
    ///
    /// A published package with ready pre-recorded audio always
    /// speaks: the 18 preview episodes carry a leftover
    /// `autoVoice: false` from authoring, and honouring it would mute
    /// finished audio the user tapped to hear. `autoVoice: false`
    /// only keeps a package subtitle-only when it has no ready audio
    /// at all. Pending clips still show their subtitle silently.
    public var effectiveAutoVoice: Bool {
        layout.autoVoice || hasReadyVoice
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }
    public func asset(_ id: String?) -> Asset? {
        guard let id else { return nil }
        return assets.first { $0.id == id }
    }
    public var endingNodes: [Node] { nodes.filter(\.isEnding) }

    /// Safe to present. Anything else is ignored and the bundled act stays.
    public var isPlayable: Bool {
        guard schema == Self.supportedSchema,
              !episodeId.trimmingCharacters(in: .whitespaces).isEmpty,
              flagshipRole != nil, version > 0,
              status == nil || status?.lowercased() == "published",
              title.isValid, !nodes.isEmpty,
              Set(nodes.map(\.id)).count == nodes.count,
              nodes.allSatisfy({ !$0.id.isEmpty }),
              let start = startNode, !start.isEnding,
              !endingNodes.isEmpty else { return false }
        for node in nodes {
            guard node.lines.allSatisfy({ $0.text.isValid }) else { return false }
            guard Set(node.options.map(\.id)).count == node.options.count else { return false }
            for option in node.options {
                guard !option.id.isEmpty, option.text.isValid else { return false }
                if let next = option.next, !next.isEmpty, self.node(next) == nil { return false }
            }
        }
        return true
    }

    /// Detail payload from `GET /v1/space-episodes/:episodeId`: the
    /// gateway envelope `{code: 0, data: {full package}}`. A bare
    /// package still decodes (disk cache from before the envelope);
    /// a non-zero code never does.
    public static func decodePlayable(_ data: Data) -> SpaceEpisode? {
        struct Envelope: Decodable {
            let code: Int?
            let data: SpaceEpisode?
        }
        if let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
           envelope.code != nil || envelope.data != nil {
            guard envelope.code == nil || envelope.code == 0,
                  let episode = envelope.data, episode.isPlayable else { return nil }
            return episode
        }
        guard let episode = try? JSONDecoder().decode(SpaceEpisode.self, from: data),
              episode.isPlayable else { return nil }
        return episode
    }

    // MARK: - Mapping onto the existing player

    /// Node id used when an option ends the episode without naming a target.
    public static let syntheticEndingID = "__remote_ending__"

    /// Build the act the existing space player already knows how to show.
    /// `assetReference` turns an asset id into a playable reference (a local
    /// file path once downloaded, otherwise a resolved https URL); returning
    /// `nil` leaves that slot empty and the player falls back gracefully.
    public func makeAct(assetReference: (String?) -> String?) -> StorySpaceAct {
        func copy(_ text: LocalizedText) -> StorySpaceAct.Copy {
            StorySpaceAct.Copy(en: text.en, zh: text.zh ?? text.en)
        }
        let needsSyntheticEnding = nodes.contains { node in
            node.options.contains { ($0.next ?? "").isEmpty }
        }
        var mapped = nodes.map { node -> StorySpaceAct.Node in
            let ending = node.isEnding
            let stage: StorySpaceAct.Stage = ending
                ? .ending
                : (StorySpaceAct.Stage(rawValue: node.stage?.lowercased() ?? "") ?? .moment)
            let lines = node.lines.isEmpty
                ? [copy(ending ? callback : hook)]
                : node.lines.map { copy($0.text) }
            return StorySpaceAct.Node(
                id: node.id,
                stage: stage == .ending && !ending ? .moment : stage,
                shotNote: "remote episode \(episodeId) node \(node.id)",
                autoNext: nil,
                handoff: ending ? copy(node.handoff ?? callback) : nil,
                scene: copy(node.place ?? title),
                lines: lines,
                options: ending ? [] : node.options.map { option in
                    StorySpaceAct.Option(
                        id: option.id,
                        text: copy(option.text),
                        // stay/miss/tomorrow markers keep their player
                        // action so selectedStay follows the choice.
                        action: option.action,
                        next: (option.next ?? "").isEmpty ? Self.syntheticEndingID : option.next!,
                        reply: option.reply.map { copy($0.text) }
                    )
                },
                background: assetReference(node.backgroundAssetId),
                fallbackAsset: nil,
                layers: nil,
                voice: assetReference(node.lines.first?.audioAssetId),
                video: nil,
                camera: false,
                isSignal: node.isSignal,
                echo: nil
            )
        }
        if needsSyntheticEnding {
            mapped.append(StorySpaceAct.Node(
                id: Self.syntheticEndingID, stage: .ending,
                shotNote: "remote episode \(episodeId) synthetic ending",
                autoNext: nil, handoff: copy(callback), scene: copy(title),
                lines: [copy(callback)], options: [],
                background: nil, fallbackAsset: nil, layers: nil,
                voice: nil, video: nil, camera: false, isSignal: false, echo: nil
            ))
        }
        return StorySpaceAct(
            title: copy(title), invitation: copy(invitation), hook: copy(hook),
            signature: copy(signature), callback: copy(callback),
            choiceSubject: copy(choiceSubject),
            storyID: "remote.\(episodeId)", version: version,
            start: startNode?.id ?? mapped.first?.id ?? "",
            mix: mix.map {
                StorySpaceAct.Mix(bgm: assetReference($0.musicAssetId),
                                  volume: $0.volume, duckRatio: $0.duck)
            },
            nodes: mapped
        )
    }

    // MARK: - Asset URLs

    /// Whether a fully resolved URL may be fetched for a package asset:
    /// HTTPS on the gateway's own host (plain HTTP only when the gateway
    /// itself is a local development base on that same host). Package
    /// data is publisher-controlled, so an asset URL pointing anywhere
    /// else — another host, a downgrade, embedded credentials — is
    /// refused rather than fetched.
    public static func isTrustedAssetURL(_ url: URL, baseURL: URL) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty,
              host == baseURL.host?.lowercased(),
              url.user == nil, url.password == nil else { return false }
        let scheme = url.scheme?.lowercased()
        let baseScheme = baseURL.scheme?.lowercased()
        // Origin means scheme + host + port: the same host on another
        // port is a different origin (another service entirely), so
        // the effective port must match the gateway base exactly.
        func effectivePort(_ candidate: URL, scheme: String?) -> Int? {
            candidate.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : nil)
        }
        guard effectivePort(url, scheme: scheme)
                == effectivePort(baseURL, scheme: baseScheme) else { return false }
        if scheme == "https" { return true }
        // Local gateway (Info.plist override): http on the same host only.
        return scheme == "http" && baseScheme == "http"
    }

    /// Redirect policy for asset/API fetches: a redirect may only stay
    /// on the trusted gateway origin. Anything else is refused, so a
    /// compromised or misconfigured endpoint cannot bounce the app —
    /// with or without credentials — to a third party.
    public static func redirectAllowed(to url: URL, baseURL: URL) -> Bool {
        isTrustedAssetURL(url, baseURL: baseURL)
    }

    /// Resolve an asset's relative `url` against the gateway base. A base
    /// carrying a path prefix (candidate gateway) keeps that prefix.
    /// Absolute URLs are accepted only when they already point at the
    /// trusted gateway origin (see `isTrustedAssetURL`); a package can
    /// never send the app to an arbitrary host.
    public static func resolvedAssetURL(_ raw: String?, baseURL: URL) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        // Protocol-relative and backslash forms are absolute URLs in
        // disguise; never resolve them against the gateway.
        guard !raw.hasPrefix("//"), !raw.contains("\\") else { return nil }
        if let absolute = URL(string: raw), absolute.scheme != nil {
            return isTrustedAssetURL(absolute, baseURL: baseURL) ? absolute : nil
        }
        // Split the query off before touching the path: asset URLs are
        // version-pinned (`.../assets/<id>?version=1`) and the query
        // must survive resolution exactly.
        let rawParts = URLComponents(string: raw)
        let rawPath = rawParts?.path ?? raw
        let basePath = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        let path: String
        if rawPath.hasPrefix("/") {
            path = (!basePath.isEmpty && !rawPath.hasPrefix(basePath + "/")) ? basePath + rawPath : rawPath
        } else {
            path = basePath + "/" + rawPath
        }
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        // percentEncodedPath keeps existing escapes intact instead of
        // encoding the percent signs a second time.
        components?.percentEncodedPath =
            path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        components?.percentEncodedQuery = rawParts?.percentEncodedQuery
        components?.fragment = nil
        return components?.url
    }

    public static func assetEndpointURL(baseURL: URL, episodeId: String,
                                        assetId: String, version: Int) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard let episode = episodeId.addingPercentEncoding(withAllowedCharacters: allowed),
              let asset = assetId.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let basePath = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.percentEncodedPath = basePath + "/v1/space-episodes/\(episode)/assets/\(asset)"
        components?.queryItems = [URLQueryItem(name: "version", value: String(version))]
        return components?.url
    }

    /// A remote package asset must declare its SHA-256: a missing or
    /// empty declaration never matches, so unverified bytes are
    /// refused rather than played. The slot stays empty (avatar /
    /// bundled sound / silent subtitle) instead.
    public static func sha256Matches(expected: String?, actualHex: String) -> Bool {
        guard let expected = expected?.trimmingCharacters(in: .whitespaces).lowercased(),
              !expected.isEmpty else { return false }
        return expected == actualHex.lowercased()
    }

    /// Whether an asset declares a usable SHA-256 (64 hex digits).
    /// Assets without one are not downloadable at all.
    public static func declaresSHA256(_ asset: Asset) -> Bool {
        guard let hash = asset.sha256?
            .trimmingCharacters(in: .whitespaces).lowercased(),
              hash.count == 64 else { return false }
        return hash.allSatisfy { $0.isHexDigit }
    }
}

/// One row of `GET /v1/space-episodes`: a summary, not a package.
/// Summaries carry metadata, layout, mix and counts only — no nodes,
/// no assets — so a summary can never be played. Selecting one
/// fetches the full package from the detail endpoint first.
public struct SpaceEpisodeSummary: Codable, Sendable, Identifiable {
    public struct VoiceSummary: Codable, Sendable {
        public let language: String?
        public let model: String?
        public let clipCount: Int?
        public let pendingCount: Int?

        private enum CodingKeys: String, CodingKey { case language, model, clipCount, pendingCount }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            language = try? box.decodeIfPresent(String.self, forKey: .language) ?? nil
            model = try? box.decodeIfPresent(String.self, forKey: .model) ?? nil
            clipCount = try? box.decodeIfPresent(Int.self, forKey: .clipCount) ?? nil
            pendingCount = try? box.decodeIfPresent(Int.self, forKey: .pendingCount) ?? nil
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(language, forKey: .language)
            try box.encodeIfPresent(model, forKey: .model)
            try box.encodeIfPresent(clipCount, forKey: .clipCount)
            try box.encodeIfPresent(pendingCount, forKey: .pendingCount)
        }
    }

    public let schema: String
    public let episodeId: String
    public let role: String
    public let name: String?
    public let templateId: String?
    public let version: Int
    public let status: String?
    public let publishedAt: String?
    public let previewAsset: SpaceEpisode.Asset?
    public let spaceAccess: SpaceEpisodeAccess?
    public let contentHash: String?
    public let title: SpaceEpisode.LocalizedText
    public let invitation: SpaceEpisode.LocalizedText
    public let hook: SpaceEpisode.LocalizedText
    public let signature: SpaceEpisode.LocalizedText
    public let callback: SpaceEpisode.LocalizedText
    public let choiceSubject: SpaceEpisode.LocalizedText
    public let entryNodeId: String?
    public let layout: SpaceEpisode.Layout
    public let mix: SpaceEpisode.Mix?
    public let nodeCount: Int?
    public let assetCount: Int?
    public let voice: VoiceSummary?

    public var id: String { "\(episodeId).v\(version)" }

    public var flagshipRole: FlagshipRole? {
        FlagshipRole(rawValue: role.lowercased()) ?? FlagshipRole(catalogID: role)
    }

    /// Safe to list. Anything else is dropped and the bundled act stays.
    public var isListable: Bool {
        schema == SpaceEpisode.supportedSchema
            && !episodeId.trimmingCharacters(in: .whitespaces).isEmpty
            && flagshipRole != nil && version > 0
            && (status == nil || status?.lowercased() == "published")
            && title.isValid
    }

    private enum CodingKeys: String, CodingKey {
        case schema, episodeId, id, role, name, templateId, version, status
        case publishedAt, contentHash, title, invitation, hook, signature, spaceAccess, previewAsset
        case callback, choiceSubject, entryNodeId, layout, mix
        case nodeCount, assetCount, voice
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        schema = try box.decodeIfPresent(String.self, forKey: .schema) ?? ""
        episodeId = try box.decodeIfPresent(String.self, forKey: .episodeId)
            ?? box.decodeIfPresent(String.self, forKey: .id) ?? ""
        role = try box.decodeIfPresent(String.self, forKey: .role) ?? ""
        name = try? box.decodeIfPresent(String.self, forKey: .name) ?? nil
        templateId = try? box.decodeIfPresent(String.self, forKey: .templateId) ?? nil
        if let number = try? box.decodeIfPresent(Int.self, forKey: .version) {
            version = number
        } else if let word = try? box.decodeIfPresent(String.self, forKey: .version) {
            version = Int(word) ?? 0
        } else {
            version = 0
        }
        status = try? box.decodeIfPresent(String.self, forKey: .status) ?? nil
        publishedAt = try? box.decodeIfPresent(String.self, forKey: .publishedAt) ?? nil
        previewAsset = try? box.decodeIfPresent(SpaceEpisode.Asset.self, forKey: .previewAsset)
        spaceAccess = try box.decodeIfPresent(SpaceEpisodeAccess.self, forKey: .spaceAccess)
        contentHash = try? box.decodeIfPresent(String.self, forKey: .contentHash) ?? nil
        title = try box.decodeIfPresent(SpaceEpisode.LocalizedText.self, forKey: .title)
            ?? SpaceEpisode.LocalizedText(en: "")
        invitation = try box.decodeIfPresent(SpaceEpisode.LocalizedText.self, forKey: .invitation) ?? title
        hook = try box.decodeIfPresent(SpaceEpisode.LocalizedText.self, forKey: .hook) ?? invitation
        signature = try box.decodeIfPresent(SpaceEpisode.LocalizedText.self, forKey: .signature) ?? hook
        callback = try box.decodeIfPresent(SpaceEpisode.LocalizedText.self, forKey: .callback) ?? hook
        choiceSubject = try box.decodeIfPresent(SpaceEpisode.LocalizedText.self, forKey: .choiceSubject) ?? title
        entryNodeId = try? box.decodeIfPresent(String.self, forKey: .entryNodeId) ?? nil
        layout = (try? box.decodeIfPresent(SpaceEpisode.Layout.self, forKey: .layout)) ?? nil
            ?? SpaceEpisode.Layout()
        mix = try? box.decodeIfPresent(SpaceEpisode.Mix.self, forKey: .mix) ?? nil
        nodeCount = try? box.decodeIfPresent(Int.self, forKey: .nodeCount) ?? nil
        assetCount = try? box.decodeIfPresent(Int.self, forKey: .assetCount) ?? nil
        voice = try? box.decodeIfPresent(VoiceSummary.self, forKey: .voice) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(schema, forKey: .schema)
        try box.encode(episodeId, forKey: .episodeId)
        try box.encode(role, forKey: .role)
        try box.encodeIfPresent(name, forKey: .name)
        try box.encodeIfPresent(templateId, forKey: .templateId)
        try box.encode(version, forKey: .version)
        try box.encodeIfPresent(status, forKey: .status)
        try box.encodeIfPresent(publishedAt, forKey: .publishedAt)
        try box.encodeIfPresent(previewAsset, forKey: .previewAsset)
        try box.encodeIfPresent(spaceAccess, forKey: .spaceAccess)
        try box.encodeIfPresent(contentHash, forKey: .contentHash)
        try box.encode(title, forKey: .title)
        try box.encode(invitation, forKey: .invitation)
        try box.encode(hook, forKey: .hook)
        try box.encode(signature, forKey: .signature)
        try box.encode(callback, forKey: .callback)
        try box.encode(choiceSubject, forKey: .choiceSubject)
        try box.encodeIfPresent(entryNodeId, forKey: .entryNodeId)
        try box.encode(layout, forKey: .layout)
        try box.encodeIfPresent(mix, forKey: .mix)
        try box.encodeIfPresent(nodeCount, forKey: .nodeCount)
        try box.encodeIfPresent(assetCount, forKey: .assetCount)
        try box.encodeIfPresent(voice, forKey: .voice)
    }
}

/// List payload from `GET /v1/space-episodes`: the gateway envelope
/// `{code: 0, data: {items: [summaries], nextCursor}}`. Legacy bare
/// shapes still decode, individual unlistable summaries are dropped,
/// and a non-zero code fails the whole list so the caller falls back
/// to the bundled acts.
public struct SpaceEpisodeList: Decodable, Sendable {
    public let summaries: [SpaceEpisodeSummary]
    public let nextCursor: String?

    public init(summaries: [SpaceEpisodeSummary], nextCursor: String? = nil) {
        self.summaries = summaries
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey {
        case code, data, episodes, items, nextCursor, next_cursor, cursor
    }

    public init(from decoder: Decoder) throws {
        if let bare = try? decoder.singleValueContainer(),
           let raw = try? bare.decode([LossySummary].self) {
            summaries = raw.compactMap(\.summary).filter(\.isListable)
            nextCursor = nil
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        if let code = try? box.decodeIfPresent(Int.self, forKey: .code), code != 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .code, in: box,
                debugDescription: "space-episodes list returned code \(code)")
        }
        // Envelope: data is {items, nextCursor}. Legacy: items/episodes
        // at the top level, or data as a bare array.
        if let payload = try? box.decodeIfPresent(Payload.self, forKey: .data) {
            summaries = payload.items.compactMap(\.summary).filter(\.isListable)
            nextCursor = payload.nextCursor
            return
        }
        var raw: [LossySummary] = []
        for key in [CodingKeys.items, .episodes, .data] {
            if let decoded = try? box.decodeIfPresent([LossySummary].self, forKey: key) {
                raw = decoded
                break
            }
        }
        summaries = raw.compactMap(\.summary).filter(\.isListable)
        var cursor: String? = nil
        for key in [CodingKeys.nextCursor, .next_cursor, .cursor] {
            if let value = try? box.decodeIfPresent(String.self, forKey: key) {
                cursor = value
                break
            }
        }
        nextCursor = cursor
    }

    private struct Payload: Decodable {
        let items: [LossySummary]
        let nextCursor: String?

        private enum CodingKeys: String, CodingKey { case items, episodes, nextCursor, next_cursor, cursor }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            var decodedItems: [LossySummary] = []
            for key in [CodingKeys.items, .episodes] {
                if let decoded = try? box.decodeIfPresent([LossySummary].self, forKey: key) {
                    decodedItems = decoded
                    break
                }
            }
            items = decodedItems
            var decodedCursor: String? = nil
            for key in [CodingKeys.nextCursor, .next_cursor, .cursor] {
                if let value = try? box.decodeIfPresent(String.self, forKey: key) {
                    decodedCursor = value
                    break
                }
            }
            nextCursor = decodedCursor
        }
    }

    private struct LossySummary: Decodable {
        let summary: SpaceEpisodeSummary?
        init(from decoder: Decoder) throws {
            summary = try? SpaceEpisodeSummary(from: decoder)
        }
    }
}

/// Per-account progress for one remote episode version. The storage key
/// carries account + role + episode + version, so an account switch or a
/// republished version never resumes somebody else's place.
public struct SpaceEpisodeProgress: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable {
        public let nodeId: String
        public let optionId: String
        public let text: String?
        /// Memory copy to save — the selected text for contract
        /// markers, never the marker literal itself.
        public let memory: String?
        public let memorySubject: String?
        /// Contract marker kind ("choice"/"miss"/"stay"/"tomorrow"),
        /// kept so a resumed episode knows a stay was chosen.
        public let marker: String?
        public init(nodeId: String, optionId: String, text: String? = nil,
                    memory: String? = nil, memorySubject: String? = nil,
                    marker: String? = nil) {
            self.nodeId = nodeId
            self.optionId = optionId
            self.text = text
            self.memory = memory
            self.memorySubject = memorySubject
            self.marker = marker
        }
    }

    public let episodeId: String
    public let role: String
    public let version: Int
    public private(set) var nodeId: String?
    public private(set) var choices: [Choice]
    /// Saved memory values (selected texts), kept across restarts.
    public private(set) var memoryMarkers: [String]
    public private(set) var startedAt: Date?
    public private(set) var completedAt: Date?
    public private(set) var endingNodeId: String?
    public private(set) var handoffText: String?
    public private(set) var choiceSubjectText: String?
    public private(set) var updatedAt: Date

    public init(episode: SpaceEpisode, now: Date = .now) {
        episodeId = episode.episodeId
        role = episode.role
        version = episode.version
        nodeId = episode.startNode?.id
        choices = []
        memoryMarkers = []
        startedAt = now
        completedAt = nil
        endingNodeId = nil
        handoffText = nil
        choiceSubjectText = nil
        updatedAt = now
    }

    public var isCompleted: Bool { completedAt != nil }

    /// A stay was chosen at the signal question (restores the
    /// player's stayed state on re-entry).
    public var choseStay: Bool { choices.contains { $0.marker == "stay" } }

    public mutating func recordChoice(nodeId: String, option: SpaceEpisode.Option,
                                      chinese: Bool, choiceSubject: String? = nil,
                                      customText: String? = nil, now: Date = .now) {
        let selected = customText ?? option.text.text(chinese: chinese)
        // Contract markers are instructions, not copy: "choice" (and
        // the signal markers) save the subject plus the selected text,
        // "" saves nothing, and the literal marker never becomes a
        // memory value. Legacy free-text values save as authored.
        let saved: String? = option.memory.flatMap { memory -> String? in
            if memory.markerKind != nil || memory.rememberChoice { return selected }
            let value = memory.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        let subject = option.memory?.subject ?? choiceSubject
        // One recorded answer per question: re-answering (double tap,
        // resume replaying a commit) replaces the earlier record
        // instead of stacking a duplicate the summary would repeat.
        choices.removeAll { $0.nodeId == nodeId }
        choices.append(Choice(nodeId: nodeId, optionId: option.id,
                              text: selected, memory: saved,
                              memorySubject: saved == nil ? nil : subject,
                              marker: option.memory?.markerKind))
        if let saved, !memoryMarkers.contains(saved) { memoryMarkers.append(saved) }
        self.nodeId = (option.next ?? "").isEmpty ? SpaceEpisode.syntheticEndingID : option.next
        updatedAt = now
    }

    /// Values the user allowed this episode to remember, in answer
    /// order, each once. A choice whose package memory is "" (or
    /// absent) contributes nothing — its selected text is never
    /// promoted into a memory by the completion summary.
    public var allowedMemoryValues: [String] {
        var seen = Set<String>()
        return choices.compactMap { choice in
            guard let value = choice.memory?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, seen.insert(value).inserted else { return nil }
            return value
        }
    }

    /// Completion summary copy: allowed values only, or `nil` when
    /// every answer was do-not-save — then no summary is written at
    /// all instead of an empty or leaked one.
    public var completionSummary: String? {
        let values = allowedMemoryValues
        return values.isEmpty ? nil : values.joined(separator: "; ")
    }

    public mutating func complete(endingNodeId: String, handoff: String?,
                                  choiceSubject: String?, now: Date = .now) {
        self.endingNodeId = endingNodeId
        nodeId = endingNodeId
        if let handoff, !handoff.isEmpty { handoffText = handoff }
        if let choiceSubject, !choiceSubject.isEmpty { choiceSubjectText = choiceSubject }
        if completedAt == nil { completedAt = now }
        updatedAt = now
    }

    /// Replay from the top. Memory markers and the handoff record stay:
    /// replaying an episode does not un-remember it.
    public mutating func restart(startNodeId: String?, now: Date = .now) {
        nodeId = startNodeId
        choices = []
        completedAt = nil
        endingNodeId = nil
        startedAt = now
        updatedAt = now
    }

    /// Keep the original input to the app's deterministic UUID derivation.
    public static func memorySeed(account: String, role: FlagshipRole, episodeId: String,
                                  version: Int, purpose: String) -> String {
        "velora:space-episode:\(role.rawValue):\(episodeId):v\(version):\(purpose):\(account.lowercased())"
    }

    /// Before sign-in the progress is under guest. On a later repair it is
    /// already under target. Rebuild both IDs without fetching the catalogue.
    public static func guestMemorySeeds(guest: String, target: String,
                                        defaults: UserDefaults) -> [String: String] {
        guard guest != target, !target.isEmpty else { return [:] }
        var seeds: [String: String] = [:]
        for account in [guest, target] {
            let prefix = "velora.account.\(escaped(account)).spaceEpisode.progress."
            for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
                guard let data = value as? Data,
                      let progress = try? JSONDecoder().decode(Self.self, from: data),
                      let role = FlagshipRole(rawValue: progress.role.lowercased())
                        ?? FlagshipRole(catalogID: progress.role),
                      key == storageKey(account: account, role: role, episodeId: progress.episodeId,
                                        version: progress.version) else { continue }
                let legacy = progress.choices.map { "choice.\($0.nodeId).\($0.optionId)" }
                for purpose in ["choiceSubject", "date"] + legacy {
                    func seed(_ owner: String) -> String {
                        memorySeed(account: owner, role: role, episodeId: progress.episodeId,
                                   version: progress.version, purpose: purpose)
                    }
                    seeds[seed(guest)] = seed(target)
                }
            }
        }
        return seeds
    }

    public static func storageKey(account: String, role: FlagshipRole,
                                  episodeId: String, version: Int) -> String {
        "velora.account.\(escaped(account)).spaceEpisode.progress.\(role.rawValue).\(escaped(episodeId)).v\(version)"
    }

    private static func escaped(_ component: String) -> String {
        component.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: ".", with: "%2E")
    }
}


extension SpaceEpisodeList {
    /// Follow `nextCursor` until the catalogue is exhausted, so an
    /// eleventh (or hundredth) episode is reachable instead of being
    /// cut off at the first page. Pages are merged in order and
    /// de-duplicated by summary id; a repeated or empty cursor, or
    /// the page cap, stops the walk rather than looping forever on a
    /// misbehaving gateway.
    public static func collectAll(
        maxPages: Int = 20,
        fetchPage: @Sendable (String?) async throws -> SpaceEpisodeList
    ) async throws -> [SpaceEpisodeSummary] {
        var merged: [SpaceEpisodeSummary] = []
        var seenIDs = Set<String>()
        var seenCursors = Set<String>()
        var cursor: String? = nil
        for _ in 0..<max(1, maxPages) {
            let page = try await fetchPage(cursor)
            for summary in page.summaries where seenIDs.insert(summary.id).inserted {
                merged.append(summary)
            }
            guard let next = page.nextCursor?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !next.isEmpty, seenCursors.insert(next).inserted else { break }
            cursor = next
        }
        return merged
    }
}

extension SpaceEpisode {
    /// Priority for background downloads. The player does not wait for a batch.
    /// In the standard episode, start the picture, line and both possible next
    /// pictures in the four available slots, before speculative reply clips.
    public func entryAssetIDs(nodeId: String?) -> [String] {
        var ordered: [String] = []
        func add(_ id: String?) {
            guard let id, !id.isEmpty, asset(id) != nil,
                  !ordered.contains(id) else { return }
            ordered.append(id)
        }
        let entry = nodeId.flatMap { node($0) } ?? startNode
        if let entry {
            add(entry.backgroundAssetId)
            for line in entry.lines { add(line.audioAssetId) }
            for option in entry.options {
                if let next = option.next, let target = node(next) {
                    add(target.backgroundAssetId)
                }
            }
        }
        add(mix?.musicAssetId)
        add(mix?.sfx?.enter)
        if let entry {
            for option in entry.options { add(option.reply?.audioAssetId) }
        }
        return ordered
    }

    /// Keep the current scene first, followed by remaining assets in scene order.
    public func backgroundPrefetchAssetIDs(entryIDs: [String]) -> [String] {
        var ordered = entryIDs.filter { asset($0) != nil }
        for id in prefetchAssetIDs(after: entryIDs) where !ordered.contains(id) {
            ordered.append(id)
        }
        return ordered
    }

    /// Every remaining downloadable asset in scene order, for the
    /// cancellable background prefetch after entry.
    public func prefetchAssetIDs(after entryIDs: [String]) -> [String] {
        var ordered: [String] = []
        func add(_ id: String?) {
            guard let id, !id.isEmpty, asset(id) != nil,
                  !entryIDs.contains(id), !ordered.contains(id) else { return }
            ordered.append(id)
        }
        for node in nodes {
            add(node.backgroundAssetId)
            for line in node.lines { add(line.audioAssetId) }
            for option in node.options {
                add(option.reply?.audioAssetId)
                add(option.imageAssetId)
            }
        }
        add(mix?.musicAssetId)
        for (_, id) in (mix?.sfx?.byMoment ?? [:]).sorted(by: { $0.key < $1.key }) {
            add(id)
        }
        // Anything declared but unreferenced still belongs to the
        // package; fetch it last rather than never.
        for asset in assets { add(asset.id) }
        return ordered
    }
}

/// Minimum on-screen time for a subtitle that has no audible voice
/// (pending clip, failed download, playback error). Without it a
/// reply flashes past in one frame; with it the line stays long
/// enough to read, scaled by length and capped so a long line never
/// wedges the space. A tap always continues sooner.
public enum SubtitleDwell {
    public static func seconds(for text: String) -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        // CJK glyphs carry a word each; count them heavier than Latin
        // characters so Chinese subtitles get comparable reading time.
        var units = 0.0
        for scalar in trimmed.unicodeScalars {
            units += (0x4E00...0x9FFF).contains(Int(scalar.value)) ? 2.2 : 1
        }
        return min(6, max(1.4, 0.9 + units * 0.055))
    }
}

/// What completing a remote episode writes to memory, and what stale
/// records it clears first. One layer only, matching the bundled
/// acts (one choice summary + the date, written together at the
/// end): per-question choice records are never written, and legacy
/// per-question records from earlier builds are cleared on
/// completion so a replay that changes an answer cannot leave the
/// old answer remembered. An all-do-not-save completion writes
/// nothing at all — no summary and no date — and clears any summary
/// or date an earlier run of this episode version left behind.
/// Nothing is written or cleared before completion, so a replay in
/// progress keeps the previous run's memory until it finishes.
public struct SpaceEpisodeMemoryPlan: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Deterministic-id purpose ("choiceSubject" / "date").
        public let purpose: String
        public let kind: CompanionMemory.Kind
        public let subject: String
        public let value: String
    }

    public let entries: [Entry]
    /// Legacy per-question purposes to delete (remembered as deleted,
    /// so a stale server snapshot cannot resurrect them).
    public let legacyPurposes: [String]
    /// Summary/date purposes to delete because this completion saved
    /// nothing. Not remembered as deleted: a later replay that does
    /// save must be able to write them again under the same ids.
    public let clearedPurposes: [String]

    public static func plan(episode: SpaceEpisode, progress: SpaceEpisodeProgress,
                            chinese: Bool, day: String?) -> SpaceEpisodeMemoryPlan {
        guard progress.isCompleted else {
            return SpaceEpisodeMemoryPlan(entries: [], legacyPurposes: [],
                                          clearedPurposes: [])
        }
        let legacy = episode.nodes.flatMap { node in
            node.options.map { "choice.\(node.id).\($0.id)" }
        }
        guard let summary = progress.completionSummary else {
            return SpaceEpisodeMemoryPlan(
                entries: [], legacyPurposes: legacy,
                clearedPurposes: ["choiceSubject", "date"])
        }
        var entries = [Entry(
            purpose: "choiceSubject", kind: .choice,
            subject: progress.choiceSubjectText
                ?? episode.choiceSubject.text(chinese: chinese),
            value: summary)]
        if let day {
            entries.append(Entry(
                purpose: "date", kind: .date,
                subject: episode.title.text(chinese: chinese), value: day))
        }
        return SpaceEpisodeMemoryPlan(entries: entries, legacyPurposes: legacy,
                                      clearedPurposes: [])
    }
}

/// Waits for a downloaded scene picture to land, however long the
/// background prefetch takes. The previous bounded wait (~20s)
/// stranded a picture that arrived later on the avatar for the rest
/// of the scene. Polling stops only on arrival or cancellation
/// (scene change / space close cancels the view task).
public enum LateAssetWait {
    public static func waitUntilPresent(
        exists: @Sendable () -> Bool,
        sleep: @Sendable () async -> Void
    ) async -> Bool {
        while !Task.isCancelled {
            if exists() { return true }
            await sleep()
        }
        return false
    }
}

/// Cancellation gate for background prefetch. Closing the space
/// during loading cancels the gate; a prepare that finishes after
/// the host disappeared must not start a prefetch nobody can cancel.
public struct PrefetchGate: Equatable, Sendable {
    public private(set) var isCancelled = false
    public init() {}
    public mutating func cancel() { isCancelled = true }
    public func mayStart(taskIsCancelled: Bool) -> Bool {
        !isCancelled && !taskIsCancelled
    }
}

/// Which space the root presenter is showing. Bundled and remote
/// episodes share the one root-level presenter and close path; a
/// late close from an older presentation must never pop a newer one.
public enum SpacePresentationRoute: Equatable, Sendable {
    case bundled
    case remote(episodeId: String, version: Int)

    public init(summary: SpaceEpisodeSummary?) {
        if let summary {
            self = .remote(episodeId: summary.episodeId, version: summary.version)
        } else {
            self = .bundled
        }
    }

    public static func shouldClose(currentID: UUID?, closingID: UUID) -> Bool {
        currentID == closingID
    }
}

extension SpaceEpisode {
    /// Two nodes can share the same subtitle. Never resolve a reply by
    /// looking up its text, or play the prompt for an unvoiced reply.
    public func playbackAssets(nodeID: String, optionID: String?) -> [Asset] {
        guard let node = node(nodeID) else { return [] }
        let ids: [String?]
        if let optionID {
            guard let option = node.options.first(where: { $0.id == optionID }) else { return [] }
            ids = [option.reply?.audioAssetId]
        } else {
            ids = node.lines.map(\.audioAssetId)
        }
        let clips = ids.compactMap { asset($0) }.filter { $0.kind == "voice" }
        return clips.count == ids.count ? clips : []
    }
}

/// Absent for the free back catalogue. The gateway owns the release instant,
/// which stays fixed across revisions, regardless of the latest publishedAt.
public struct SpaceEpisodeAccess: Codable, Sendable, Equatable {
    public let proOnly: Bool?
    public let freeAt: String?

    public let releaseDate: Date?

    private enum CodingKeys: String, CodingKey { case proOnly, freeAt }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        proOnly = try box.decodeIfPresent(Bool.self, forKey: .proOnly)
        freeAt = try box.decodeIfPresent(String.self, forKey: .freeAt)
        guard proOnly != true, let freeAt else {
            releaseDate = nil
            return
        }
        // Parse once per catalogue entry, never while scrolling the shelf.
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        releaseDate = parser.date(from: freeAt) ?? ISO8601DateFormatter().date(from: freeAt)
    }

    public func requiresPro(at now: Date = .now) -> Bool {
        guard let releaseDate else { return true }
        return now < releaseDate
    }
}

extension SpaceEpisodeSummary {
    public func locked(hasPro: Bool, at now: Date = .now) -> Bool {
        !hasPro && spaceAccess?.requiresPro(at: now) == true
    }
}
