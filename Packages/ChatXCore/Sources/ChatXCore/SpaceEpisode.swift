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
        public let options: Bool
        public let composer: Bool
        public let call: Bool
        public let autoVoice: Bool
        public let sfx: Bool
        public let resume: Bool
        /// `nil` keeps the player's built-in ending suggestions, an empty
        /// array hides them, otherwise these exact lines are offered.
        public let endingSuggestions: [LocalizedText]?

        public init(theme: String? = nil, options: Bool = true, composer: Bool = true,
                    call: Bool = true, autoVoice: Bool = true, sfx: Bool = true,
                    resume: Bool = true, endingSuggestions: [LocalizedText]? = nil) {
            self.theme = theme
            self.options = options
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
            options = Self.decodeFlag(box, .options) ?? true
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
            try box.encode(options, forKey: .options)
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
        public let musicAssetId: String?
        public let volume: Double?
        /// Fraction of `volume` kept under her voice (0...1).
        public let duck: Double?

        private enum CodingKeys: String, CodingKey { case musicAssetId, volume, duck, duckRatio }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            musicAssetId = try box.decodeIfPresent(String.self, forKey: .musicAssetId)
            volume = Self.decodeNumber(box, .volume)
            duck = Self.decodeNumber(box, .duck) ?? Self.decodeNumber(box, .duckRatio)
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(musicAssetId, forKey: .musicAssetId)
            try box.encodeIfPresent(volume, forKey: .volume)
            try box.encodeIfPresent(duck, forKey: .duck)
        }

        private static func decodeNumber(_ box: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
            if let value = try? box.decodeIfPresent(Double.self, forKey: key) { return value }
            if let word = try? box.decodeIfPresent(String.self, forKey: key) {
                return Double(word)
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

    /// What choosing an option should remember. Arrives as a plain string
    /// or `{subject, value}`; either way the marker text is preserved.
    public struct OptionMemory: Codable, Sendable, Equatable {
        public let subject: String?
        public let value: String

        public init(subject: String?, value: String) {
            self.subject = subject
            self.value = value
        }

        private enum CodingKeys: String, CodingKey { case subject, value, text, memory, kind }

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let plain = try? single.decode(String.self) {
                subject = nil
                value = plain
                return
            }
            let box = try decoder.container(keyedBy: CodingKeys.self)
            subject = try box.decodeIfPresent(String.self, forKey: .subject)
            value = try box.decodeIfPresent(String.self, forKey: .value)
                ?? box.decodeIfPresent(String.self, forKey: .text)
                ?? box.decodeIfPresent(String.self, forKey: .memory)
                ?? ""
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
        public let tag: String?
        public let text: LocalizedText
        public let reply: Reply?
        /// Next node id; `nil`/empty means this choice ends the episode.
        public let next: String?
        public let memory: OptionMemory?

        private enum CodingKeys: String, CodingKey { case id, tag, text, reply, next, memory }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            id = try box.decodeIfPresent(String.self, forKey: .id) ?? ""
            tag = try? box.decodeIfPresent(String.self, forKey: .tag) ?? nil
            text = try box.decodeIfPresent(LocalizedText.self, forKey: .text) ?? LocalizedText(en: "")
            reply = try? box.decodeIfPresent(Reply.self, forKey: .reply) ?? nil
            next = try? box.decodeIfPresent(String.self, forKey: .next) ?? nil
            // `memory: true` means "remember this choice" with no copy.
            if let flag = try? box.decodeIfPresent(Bool.self, forKey: .memory) {
                memory = flag ? OptionMemory(subject: nil, value: "") : nil
            } else {
                memory = try? box.decodeIfPresent(OptionMemory.self, forKey: .memory) ?? nil
            }
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(id, forKey: .id)
            try box.encodeIfPresent(tag, forKey: .tag)
            try box.encode(text, forKey: .text)
            try box.encodeIfPresent(reply, forKey: .reply)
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
        public let language: String?
        public let model: String?
        /// Clip ids the package declares; playback itself keys off the
        /// per-line / per-reply `audioAssetId`, so clip shape stays loose.
        public let clipAssetIds: [String]

        private enum CodingKeys: String, CodingKey { case language, model, clips }

        public init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            language = try? box.decodeIfPresent(String.self, forKey: .language) ?? nil
            model = try? box.decodeIfPresent(String.self, forKey: .model) ?? nil
            struct Clip: Decodable {
                let id: String?
                let assetId: String?
                let audioAssetId: String?
            }
            if let clips = try? box.decodeIfPresent([Clip].self, forKey: .clips) {
                clipAssetIds = clips.compactMap { $0.assetId ?? $0.audioAssetId ?? $0.id }
            } else if let clips = try? box.decodeIfPresent([String].self, forKey: .clips) {
                clipAssetIds = clips
            } else {
                clipAssetIds = []
            }
        }

        public func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encodeIfPresent(language, forKey: .language)
            try box.encodeIfPresent(model, forKey: .model)
            try box.encode(clipAssetIds, forKey: .clips)
        }
    }

    public let schema: String
    public let episodeId: String
    public let role: String
    public let version: Int
    public let status: String?
    public let publishedAt: String?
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
    public let startNodeId: String?

    private enum CodingKeys: String, CodingKey {
        case schema, episodeId, id, role, version, status, publishedAt, contentHash
        case title, invitation, hook, signature, callback, choiceSubject
        case layout, mix, nodes, assets, voice, startNodeId, start
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        schema = try box.decodeIfPresent(String.self, forKey: .schema) ?? ""
        episodeId = try box.decodeIfPresent(String.self, forKey: .episodeId)
            ?? box.decodeIfPresent(String.self, forKey: .id) ?? ""
        role = try box.decodeIfPresent(String.self, forKey: .role) ?? ""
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
        startNodeId = (try? box.decodeIfPresent(String.self, forKey: .startNodeId)) ?? nil
            ?? ((try? box.decodeIfPresent(String.self, forKey: .start)) ?? nil)
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(schema, forKey: .schema)
        try box.encode(episodeId, forKey: .episodeId)
        try box.encode(role, forKey: .role)
        try box.encode(version, forKey: .version)
        try box.encodeIfPresent(status, forKey: .status)
        try box.encodeIfPresent(publishedAt, forKey: .publishedAt)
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
        try box.encodeIfPresent(startNodeId, forKey: .startNodeId)
    }

    // MARK: - Validation and lookup

    public var flagshipRole: FlagshipRole? {
        FlagshipRole(rawValue: role.lowercased()) ?? FlagshipRole(catalogID: role)
    }

    public var startNode: Node? {
        if let startNodeId, let node = node(startNodeId) { return node }
        return nodes.first { $0.stage?.lowercased() == "opening" } ?? nodes.first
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

    public static func decodePlayable(_ data: Data) -> SpaceEpisode? {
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
                        action: .say,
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
                isSignal: false,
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

    /// Resolve an asset's relative `url` against the gateway base. A base
    /// carrying a path prefix (candidate gateway) keeps that prefix.
    public static func resolvedAssetURL(_ raw: String?, baseURL: URL) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let absolute = URL(string: raw), let scheme = absolute.scheme?.lowercased(),
           scheme == "https" || scheme == "http", absolute.host?.isEmpty == false {
            return absolute
        }
        let basePath = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
        let path: String
        if raw.hasPrefix("/") {
            path = (!basePath.isEmpty && !raw.hasPrefix(basePath + "/")) ? basePath + raw : raw
        } else {
            path = basePath + "/" + raw
        }
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        // percentEncodedPath keeps existing escapes intact instead of
        // encoding the percent signs a second time.
        components?.percentEncodedPath =
            path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        components?.query = nil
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

    /// `nil`/empty expected hash means the package declared none; the bytes
    /// are then accepted unverified rather than blocking playback.
    public static func sha256Matches(expected: String?, actualHex: String) -> Bool {
        guard let expected = expected?.trimmingCharacters(in: .whitespaces).lowercased(),
              !expected.isEmpty else { return true }
        return expected == actualHex.lowercased()
    }
}

/// List payload from `GET /v1/space-episodes`. Accepts a bare array or an
/// envelope, and drops individual unplayable packages instead of failing
/// the whole list.
public struct SpaceEpisodeList: Decodable, Sendable {
    public let episodes: [SpaceEpisode]
    public let nextCursor: String?

    public init(episodes: [SpaceEpisode], nextCursor: String? = nil) {
        self.episodes = episodes
        self.nextCursor = nextCursor
    }

    private enum CodingKeys: String, CodingKey {
        case episodes, items, data, nextCursor, next_cursor, cursor
    }

    public init(from decoder: Decoder) throws {
        if let bare = try? decoder.singleValueContainer(),
           let raw = try? bare.decode([LossyEpisode].self) {
            episodes = raw.compactMap(\.episode).filter(\.isPlayable)
            nextCursor = nil
            return
        }
        let box = try decoder.container(keyedBy: CodingKeys.self)
        var raw: [LossyEpisode] = []
        for key in [CodingKeys.episodes, .items, .data] {
            if let decoded = try? box.decodeIfPresent([LossyEpisode].self, forKey: key) {
                raw = decoded
                break
            }
        }
        episodes = raw.compactMap(\.episode).filter(\.isPlayable)
        var cursor: String? = nil
        for key in [CodingKeys.nextCursor, .next_cursor, .cursor] {
            if let value = try? box.decodeIfPresent(String.self, forKey: key) {
                cursor = value
                break
            }
        }
        nextCursor = cursor
    }

    private struct LossyEpisode: Decodable {
        let episode: SpaceEpisode?
        init(from decoder: Decoder) throws {
            episode = try? SpaceEpisode(from: decoder)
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
        public let memory: String?
        public let memorySubject: String?
        public init(nodeId: String, optionId: String, text: String? = nil,
                    memory: String? = nil, memorySubject: String? = nil) {
            self.nodeId = nodeId
            self.optionId = optionId
            self.text = text
            self.memory = memory
            self.memorySubject = memorySubject
        }
    }

    public let episodeId: String
    public let role: String
    public let version: Int
    public private(set) var nodeId: String?
    public private(set) var choices: [Choice]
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

    public mutating func recordChoice(nodeId: String, option: SpaceEpisode.Option,
                                      chinese: Bool, now: Date = .now) {
        let marker = option.memory.flatMap { memory -> String? in
            let value = memory.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
            // `memory: true` with no copy remembers the chosen line itself.
            return option.text.text(chinese: chinese)
        }
        choices.append(Choice(nodeId: nodeId, optionId: option.id,
                              text: option.text.text(chinese: chinese), memory: marker,
                              memorySubject: option.memory?.subject))
        if let marker, !memoryMarkers.contains(marker) { memoryMarkers.append(marker) }
        self.nodeId = (option.next ?? "").isEmpty ? SpaceEpisode.syntheticEndingID : option.next
        updatedAt = now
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

    public static func storageKey(account: String, role: FlagshipRole,
                                  episodeId: String, version: Int) -> String {
        "velora.account.\(escaped(account)).spaceEpisode.progress.\(role.rawValue).\(escaped(episodeId)).v\(version)"
    }

    private static func escaped(_ component: String) -> String {
        component.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: ".", with: "%2E")
    }
}
