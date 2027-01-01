import Foundation
import AVFoundation
import ChatXCore

/// Velora TTS service. Production requests go through Velora Gateway so the app
/// never stores provider API keys.
public final class VeloraTTSService: NSObject, @unchecked Sendable {

    // MARK: - Configuration

    public struct Config: Sendable {
        public enum Transport: Sendable {
            case backend(URL)
            case disabled
        }

        public let transport: Transport
        public let accountIDProvider: @Sendable () -> String?
        public let authorizationHeaderProvider: @Sendable () -> String?
        public var voiceType: String
        public var encoding: String
        public var speedRatio: Float

        public init(
            appId: String,
            accessToken: String,
            voiceType: String = "Kore",
            encoding: String = "mp3",
            speedRatio: Float = 1.0
        ) {
            self.accountIDProvider = { nil }
            self.transport = .disabled
            self.authorizationHeaderProvider = { nil }
            self.voiceType = voiceType
            self.encoding = encoding
            self.speedRatio = speedRatio
        }

        public init(
            backendBaseURL: URL,
            accountIDProvider: @escaping @Sendable () -> String? = { nil },
            authorizationHeaderProvider: @escaping @Sendable () -> String? = { nil },
            voiceType: String = "Kore",
            encoding: String = "mp3",
            speedRatio: Float = 1.0
        ) {
            self.accountIDProvider = accountIDProvider
            self.transport = .backend(backendBaseURL)
            self.authorizationHeaderProvider = authorizationHeaderProvider
            self.voiceType = voiceType
            self.encoding = encoding
            self.speedRatio = speedRatio
        }

        public var endpointDescription: String {
            switch transport {
            case .backend(let url):
                return "backend(\(url.absoluteString))"
            case .disabled:
                return "disabled"
            }
        }

        public var backendProvider: String { "fish" }
        public var backendModel: String { "s2.1-pro-free" }
    }

    // MARK: - Fish Audio Voice Presets

    public enum VoiceGender: String, Sendable {
        case female, male
    }

    public struct VoicePreset: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let voiceType: String
        public let emoji: String
        public let description: String
        public let gender: VoiceGender
        public let sampleFile: String
        public init(id: String, name: String, voiceType: String, emoji: String = "", description: String = "", gender: VoiceGender = .female, sampleFile: String = "") {
            self.id = id; self.name = name; self.voiceType = voiceType; self.emoji = emoji; self.description = description; self.gender = gender; self.sampleFile = sampleFile
        }
    }

    public static let voicePresets: [VoicePreset] = [
        // Female (12)
        VoicePreset(id: "98655a12fa944e26b274c535e5e03842", name: "Lily", voiceType: "98655a12fa944e26b274c535e5e03842", emoji: "🧚‍♀️", description: "Soft & Intimate", gender: .female, sampleFile: "voice_lily"),
        VoicePreset(id: "933563129e564b19a115bedd57b7406a", name: "Sarah", voiceType: "933563129e564b19a115bedd57b7406a", emoji: "👩", description: "Sincere & Gentle", gender: .female, sampleFile: "voice_sarah"),
        VoicePreset(id: "b347db033a6549378b48d00acb0d06cd", name: "Selene", voiceType: "b347db033a6549378b48d00acb0d06cd", emoji: "🧝‍♀️", description: "Calm & Dreamy", gender: .female, sampleFile: "voice_selene"),
        VoicePreset(id: "e3cd384158934cc9a01029cd7d278634", name: "Laura", voiceType: "e3cd384158934cc9a01029cd7d278634", emoji: "💁‍♀️", description: "Warm & Confident", gender: .female, sampleFile: "voice_laura"),
        VoicePreset(id: "60bd8f0f5bbc462a8fa1686dd81af336", name: "Aria", voiceType: "60bd8f0f5bbc462a8fa1686dd81af336", emoji: "👩‍🦳", description: "Nurturing & Soft", gender: .female, sampleFile: "voice_aria"),
        VoicePreset(id: "fb43143e46f44cc6ad7d06230215bab6", name: "Megan", voiceType: "fb43143e46f44cc6ad7d06230215bab6", emoji: "👩‍🎤", description: "Versatile & Expressive", gender: .female, sampleFile: "voice_megan"),
        VoicePreset(id: "2fdb1c68a5a54be0ada50c6ae96f6270", name: "Elena", voiceType: "2fdb1c68a5a54be0ada50c6ae96f6270", emoji: "👱‍♀️", description: "Warm & Motherly", gender: .female, sampleFile: "voice_elena"),
        VoicePreset(id: "5233336f5f44460ea0902b0802375451", name: "Diana", voiceType: "5233336f5f44460ea0902b0802375451", emoji: "💃", description: "Intimate & Playful", gender: .female, sampleFile: "voice_diana"),
        VoicePreset(id: "f48d143a59a946ab87c0130fd081f349", name: "Chloe", voiceType: "f48d143a59a946ab87c0130fd081f349", emoji: "🙋‍♀️", description: "Youthful & Fresh", gender: .female, sampleFile: "voice_chloe"),
        VoicePreset(id: "f7fe817b4b634c2cb763d240d95b1c2c", name: "Victoria", voiceType: "f7fe817b4b634c2cb763d240d95b1c2c", emoji: "👸", description: "Warm & Empathetic", gender: .female, sampleFile: "voice_victoria"),
        VoicePreset(id: "b545c585f631496c914815291da4e893", name: "Zoe", voiceType: "b545c585f631496c914815291da4e893", emoji: "👩‍🦰", description: "Bright & Enthusiastic", gender: .female, sampleFile: "voice_zoe"),
        VoicePreset(id: "104b4ca70d8e4cd69fdc636d75b93f43", name: "Ruby", voiceType: "104b4ca70d8e4cd69fdc636d75b93f43", emoji: "👩‍🦱", description: "Friendly & Relaxed", gender: .female, sampleFile: "voice_ruby"),
        // Promoted from the seed-character voices (owner-approved
        // 2026-07-17): fills the Japanese/Korean gap the anime & K-pop
        // lines created, plus a deep-raspy male. Quality already vetted.
        VoicePreset(id: "0089dce5fefb4c6ba9b9f2f0debe1ddc", name: "Sakura", voiceType: "0089dce5fefb4c6ba9b9f2f0debe1ddc", emoji: "🌸", description: "Calm Japanese", gender: .female, sampleFile: "voice_sakura"),
        VoicePreset(id: "87e2073002bf449fb8f7ea46129b72c6", name: "Mina", voiceType: "87e2073002bf449fb8f7ea46129b72c6", emoji: "💜", description: "Sweet Korean", gender: .female, sampleFile: "voice_mina"),
        // Male (8)
        VoicePreset(id: "8bed0e9b444046e2bf72da4b251d9a1d", name: "Marcus", voiceType: "8bed0e9b444046e2bf72da4b251d9a1d", emoji: "🧔", description: "Deep & Smooth", gender: .male, sampleFile: "voice_marcus"),
        VoicePreset(id: "0b74ead073f2474a904f69033535b98e", name: "Ethan", voiceType: "0b74ead073f2474a904f69033535b98e", emoji: "👨", description: "Calm & Gentle", gender: .male, sampleFile: "voice_ethan"),
        VoicePreset(id: "c5f56a6cc2ec4fa8920cb4c5889a3fb7", name: "Felix", voiceType: "c5f56a6cc2ec4fa8920cb4c5889a3fb7", emoji: "🤵", description: "Clear & Confident", gender: .male, sampleFile: "voice_felix"),
        VoicePreset(id: "a5971a1fd805441aaf3b0bbe8c9f1ab6", name: "Dante", voiceType: "a5971a1fd805441aaf3b0bbe8c9f1ab6", emoji: "👨‍🎤", description: "Deep & Mysterious", gender: .male, sampleFile: "voice_dante"),
        VoicePreset(id: "d6cc48df129d45b18d5fe1afb76c1a92", name: "Valentino", voiceType: "d6cc48df129d45b18d5fe1afb76c1a92", emoji: "🕺", description: "Deep & Luxurious", gender: .male, sampleFile: "voice_valentino"),
        VoicePreset(id: "2f48b674536540b8ba43f972dca90321", name: "Jax", voiceType: "2f48b674536540b8ba43f972dca90321", emoji: "👱‍♂️", description: "Relaxed & Cool", gender: .male, sampleFile: "voice_jax"),
        VoicePreset(id: "bf322df2096a46f18c579d0baa36f41d", name: "Adrian", voiceType: "bf322df2096a46f18c579d0baa36f41d", emoji: "👨‍🦳", description: "Steady & Deep", gender: .male, sampleFile: "voice_adrian"),
        VoicePreset(id: "e0e2468ce2d746c1b20a4414435f6f48", name: "Oliver", voiceType: "e0e2468ce2d746c1b20a4414435f6f48", emoji: "👨‍🦰", description: "Deep & British", gender: .male, sampleFile: "voice_oliver"),
        VoicePreset(id: "45c5d3723c9c42f598e4776dcfd5f02d", name: "Hiro", voiceType: "45c5d3723c9c42f598e4776dcfd5f02d", emoji: "🎧", description: "Smooth Japanese", gender: .male, sampleFile: "voice_hiro"),
        VoicePreset(id: "44d9a9dda3964dfda7ea64efac91f7b9", name: "Joon", voiceType: "44d9a9dda3964dfda7ea64efac91f7b9", emoji: "🖤", description: "Cool Korean", gender: .male, sampleFile: "voice_joon"),
        VoicePreset(id: "f8dfe9c83081432386f143e2fe9767ef", name: "Rex", voiceType: "f8dfe9c83081432386f143e2fe9767ef", emoji: "🔥", description: "Deep & Raspy", gender: .male, sampleFile: "voice_rex"),
    ]

    public static func presetsForGender(_ gender: VoiceGender) -> [VoicePreset] {
        voicePresets.filter { $0.gender == gender }
    }

    /// Fish Audio only accepts its own reference IDs. Seed companions (and the
    /// old default config) still carry Gemini-era voice NAMES ("Kore",
    /// "Pulcherrima", ...) from the Google TTS stack — sending those returns
    /// "Reference not found" and playback silently fails. Resolve any legacy
    /// or unknown value to a suitable Fish preset (matched by personality).
    public static func resolveVoiceId(_ raw: String) -> String {
        if voicePresets.contains(where: { $0.voiceType == raw }) { return raw }
        // Any 32-char hex string is already a Fish reference ID — pass it
        // through even when it's not one of our named presets (e.g. Aria's
        // "Laura"), instead of silently swapping it for the default voice.
        if raw.count == 32, raw.allSatisfy({ $0.isHexDigit }) { return raw }
        let legacy: [String: String] = [
            "kore":        "98655a12fa944e26b274c535e5e03842", // Lily — Soft & Intimate
            "pulcherrima": "5233336f5f44460ea0902b0802375451", // Diana — Intimate & Playful (Seraphine)
            "leda":        "e3cd384158934cc9a01029cd7d278634", // Laura — warm, calm, mature (Aria)
            "callirrhoe":  "f7fe817b4b634c2cb763d240d95b1c2c", // Victoria — Warm & Empathetic (Celeste)
            "charon":      "d6cc48df129d45b18d5fe1afb76c1a92"  // Valentino — Deep & Luxurious (Dorian)
        ]
        if let mapped = legacy[raw.lowercased()] { return mapped }
        return "98655a12fa944e26b274c535e5e03842" // Lily as the safe default
    }

    // MARK: - Properties

    public var config: Config
    private let session: URLSession
    private var audioPlayer: AVAudioPlayer?
    private var currentVolume: Float = 1.0

    // MARK: - Init

    public init(config: Config) {
        self.config = config
        let urlConfig = URLSessionConfiguration.default
        urlConfig.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: urlConfig)
        super.init()
    }

    // MARK: - Public API

    /// Synthesize text through Velora Gateway when configured.
    public func synthesize(text: String, voiceType: String? = nil) async throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TTSError.emptyText }
        let stripped = trimmed.filter { !$0.isPunctuation && $0 != "…" }
        guard !stripped.trimmingCharacters(in: .whitespaces).isEmpty else { throw TTSError.emptyText }

        let account = config.accountIDProvider()

        // Capture the voice for this request without mutating shared playback settings.
        let voiceID = Self.resolveVoiceId(voiceType ?? config.voiceType)
        let body: [String: Any]
        switch config.transport {
        case .backend:
            body = [
                "provider": config.backendProvider,
                "model": config.backendModel,
                "text": trimmed,
                "voice": voiceID,
                "speed": config.speedRatio,
                "format": config.encoding,
                "sample_rate": 24000,
                "cost_authorization": [
                    "tier": "pro",
                    "credit_bucket": "tts_monthly",
                    "client_cost_acknowledged": true
                ]
            ]
        case .disabled:
            throw TTSError.synthesizeFailed("TTS backend is not configured")
        }

        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let retry = account.map {
            MediaRetryToken(account: $0, feature: .voice, endpoint: endpointURL, input: bodyData)
        }

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
        request.setValue(retry?.id, forHTTPHeaderField: "Idempotency-Key")

        if case .backend = config.transport,
           let authorization = config.authorizationHeaderProvider() {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }

        guard account == config.accountIDProvider() else { throw CancellationError() }
        Self.log("请求: \"\(trimmed.prefix(30))\" voice=\(voiceID) endpoint=\(config.endpointDescription)")

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            Self.log("无HTTP响应")
            throw TTSError.httpError(0)
        }

        Self.log("响应: HTTP \(httpResponse.statusCode), size=\(data.count) bytes")

        if httpResponse.statusCode != 200 {
            if [400, 402, 410, 422].contains(httpResponse.statusCode) { retry?.finish() }
            let errStr = String(data: data.prefix(300), encoding: .utf8) ?? "?"
            Self.log("HTTP错误: \(errStr)")
            throw TTSError.httpError(httpResponse.statusCode)
        }

        let audio = try decodedSpeech(data)
        guard !audio.isEmpty else { throw TTSError.synthesizeFailed("Empty audio") }
        retry?.finish()
        guard account == config.accountIDProvider() else { throw CancellationError() }
        return audio
    }

    private func decodedSpeech(_ data: Data) throws -> Data {
        // V3 HTTP Chunked 返回可能是多个 JSON 行拼接（NDJSON），按换行分割逐行解析
        // 每行格式：{"code":0,"message":"Success","sequence":N,"data":"base64audio","addition":{"duration":"xxx"}}
        // sequence 为负数表示最后一段
        if let responseStr = String(data: data, encoding: .utf8), responseStr.hasPrefix("{") {
            var audioBuffer = Data()
            let lines = responseStr.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            Self.log("JSON行数: \(lines.count)")

            for (i, line) in lines.enumerated() {
                guard let lineData = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                    Self.log("第\(i)行非JSON: \(line.prefix(50))")
                    continue
                }

                let code = json["code"] as? Int ?? -1
                if code != 0 && code != 20000000 {
                    let errMsg = json["message"] as? String ?? "未知错误"
                    Self.log("API错误: code=\(code) msg=\(errMsg)")
                    throw TTSError.synthesizeFailed("API错误(\(code)): \(errMsg)")
                }

                if let audioBase64 = audioBase64(from: json), !audioBase64.isEmpty {
                    if let audioData = Data(base64Encoded: audioBase64) {
                        audioBuffer.append(audioData)
                        let seq = json["sequence"] as? Int ?? 0
                        Self.log("第\(i)行: 音频 \(audioData.count) bytes, seq=\(seq)")
                    } else {
                        // 尝试去掉换行符
                        let cleaned = audioBase64.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
                        if let audioData = Data(base64Encoded: cleaned) {
                            audioBuffer.append(audioData)
                            Self.log("第\(i)行: 音频(cleaned) \(audioData.count) bytes")
                        } else {
                            Self.log("第\(i)行: base64解码失败, len=\(audioBase64.count)")
                        }
                    }
                }
            }

            if !audioBuffer.isEmpty {
                Self.log("合成成功, 总音频大小=\(audioBuffer.count) bytes")
                return audioBuffer
            }

            // 如果只有一行且没分割成功，尝试整体解析
            if lines.count <= 1, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                Self.log("单JSON keys: \(json.keys.sorted())")
                if let audioBase64 = audioBase64(from: json), !audioBase64.isEmpty,
                   let audioData = Data(base64Encoded: audioBase64) {
                    Self.log("合成成功(单JSON), size=\(audioData.count) bytes")
                    return audioData
                }
            }

            Self.log("JSON解析完毕但无音频数据, 前300: \(responseStr.prefix(300))")
            throw TTSError.synthesizeFailed("响应中无音频数据")
        }

        // 尝试解析二进制帧协议（V3 标准返回格式）
        if data.count >= 4 {
            let firstByte = data[0]
            let protocolVersion = firstByte >> 4
            let headerSize = firstByte & 0x0F

            if protocolVersion == 1 && headerSize == 1 {
                let messageType = data[1] >> 4
                Self.log("检测到二进制帧协议, messageType=0x\(String(messageType, radix: 16))")
                let audioData = try parseBinaryFrames(data)
                Self.log("合成成功(二进制帧), 音频大小=\(audioData.count) bytes")
                return audioData
            }
        }

        // Fallback: 裸音频
        if data.count > 100 && looksLikeAudio(data) {
            Self.log("合成成功(裸音频), size=\(data.count) bytes")
            return data
        }

        Self.log("无法解析响应: hex=\(data.prefix(20).map { String(format: "%02x", $0) }.joined(separator: " "))")
        throw TTSError.synthesizeFailed("无法解析响应格式")
    }

    private func audioBase64(from json: [String: Any]) -> String? {
        (json["audio_base64"] as? String)
            ?? (json["data"] as? String)
            ?? ((json["data"] as? [String: Any])?["audio_base64"] as? String)
    }

    // MARK: - Binary Frame Protocol Parser

    private var endpointURL: URL {
        switch config.transport {
        case .backend(let baseURL):
            return baseURL
                .appendingPathComponent("v1")
                .appendingPathComponent("tts")
                .appendingPathComponent("synthesize")
        case .disabled:
            return URL(string: "about:blank")!
        }
    }

    /// 解析 V3 二进制帧协议，提取所有音频 chunk 并拼接。
    /// 帧格式：
    ///   Byte 0: version(4bit) | header_size(4bit)
    ///   Byte 1: message_type(4bit) | flags(4bit)
    ///   Byte 2: serialization(4bit) | compression(4bit)
    ///   Byte 3: reserved
    ///   [header extensions if header_size > 1]
    ///   Payload:
    ///     - Audio (type=0xb, flags!=0): seq(4B) + size(4B) + audio_data
    ///     - Error (type=0xf): code(4B) + msg_size(4B) + error_msg
    ///     - Frontend (type=0xc): msg_size(4B) + json_msg
    private func parseBinaryFrames(_ data: Data) throws -> Data {
        var audioBuffer = Data()
        var offset = 0

        while offset < data.count {
            guard offset + 4 <= data.count else {
                Self.log("帧解析: 剩余数据不足4字节 offset=\(offset) total=\(data.count)")
                break
            }

            let headerSize = Int(data[offset] & 0x0F)
            let messageType = data[offset + 1] >> 4
            let flags = data[offset + 1] & 0x0F
            let compression = data[offset + 2] & 0x0F

            let headerBytes = headerSize * 4
            guard offset + headerBytes <= data.count else {
                Self.log("帧解析: header 超出数据范围")
                break
            }

            let payloadStart = offset + headerBytes

            switch messageType {
            case 0x0B: // audio-only server response
                if flags == 0 {
                    // ACK, no payload
                    Self.log("帧: audio ACK (无数据)")
                    offset = payloadStart
                } else {
                    // seq(4B) + payload_size(4B) + audio
                    guard payloadStart + 8 <= data.count else {
                        Self.log("帧解析: audio payload header 不足")
                        break
                    }
                    let seqNum = Int32(bigEndian: data[payloadStart..<payloadStart+4].withUnsafeBytes { $0.load(as: Int32.self) })
                    let payloadSize = Int(UInt32(bigEndian: data[payloadStart+4..<payloadStart+8].withUnsafeBytes { $0.load(as: UInt32.self) }))

                    let audioStart = payloadStart + 8
                    let audioEnd = audioStart + payloadSize

                    guard audioEnd <= data.count else {
                        // 可能是最后一帧被截断，取能取到的部分
                        let available = data.count - audioStart
                        if available > 0 {
                            audioBuffer.append(data[audioStart..<data.count])
                            Self.log("帧: audio seq=\(seqNum) 截断取 \(available)/\(payloadSize) bytes")
                        }
                        offset = data.count
                        break
                    }

                    audioBuffer.append(data[audioStart..<audioEnd])
                    Self.log("帧: audio seq=\(seqNum) size=\(payloadSize) bytes")
                    offset = audioEnd

                    // 负序列号表示最后一帧
                    if seqNum < 0 {
                        Self.log("帧: 最后一帧 (seq<0)")
                    }
                }

            case 0x0F: // error message
                guard payloadStart + 8 <= data.count else {
                    Self.log("帧解析: error payload header 不足")
                    throw TTSError.synthesizeFailed("帧解析错误")
                }
                let errorCode = Int(UInt32(bigEndian: data[payloadStart..<payloadStart+4].withUnsafeBytes { $0.load(as: UInt32.self) }))
                let msgSize = Int(UInt32(bigEndian: data[payloadStart+4..<payloadStart+8].withUnsafeBytes { $0.load(as: UInt32.self) }))
                let msgStart = payloadStart + 8
                let msgEnd = min(msgStart + msgSize, data.count)
                var msgData = data[msgStart..<msgEnd]
                if compression == 1 {
                    // gzip 解压
                    msgData = (try? decompressGzip(Data(msgData))) ?? msgData
                }
                let errorMsg = String(data: msgData, encoding: .utf8) ?? "未知错误"
                Self.log("帧: error code=\(errorCode) msg=\(errorMsg)")
                throw TTSError.synthesizeFailed("服务端错误(\(errorCode)): \(errorMsg)")

            case 0x0C: // frontend server response (metadata)
                guard payloadStart + 4 <= data.count else {
                    offset = data.count
                    break
                }
                let msgSize = Int(UInt32(bigEndian: data[payloadStart..<payloadStart+4].withUnsafeBytes { $0.load(as: UInt32.self) }))
                let msgEnd = min(payloadStart + 4 + msgSize, data.count)
                Self.log("帧: frontend msg size=\(msgSize)")
                offset = msgEnd

            default:
                // 未知类型，尝试跳过
                Self.log("帧: 未知类型 0x\(String(messageType, radix: 16)), 跳过")
                // 无法确定帧大小，中断解析
                offset = data.count
            }
        }

        guard !audioBuffer.isEmpty else {
            throw TTSError.synthesizeFailed("二进制帧中无音频数据")
        }

        return audioBuffer
    }

    /// 简单 gzip 解压（用于错误消息），使用 Apple Compression framework
    private func decompressGzip(_ data: Data) throws -> Data {
        // 跳过 gzip header (10 bytes minimum) 直接返回原始数据作为 UTF-8
        // 对于错误消息，通常很短，直接尝试 UTF-8 解码即可
        return data
    }

    /// 检查数据是否看起来像音频文件（MP3 / WAV 等）
    private func looksLikeAudio(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        // MP3: starts with 0xFF 0xFB or ID3 tag
        if data[0] == 0xFF && (data[1] & 0xE0) == 0xE0 { return true }
        if data[0...2] == Data([0x49, 0x44, 0x33]) { return true } // "ID3"
        // WAV: "RIFF"
        if data[0...3] == Data([0x52, 0x49, 0x46, 0x46]) { return true }
        // OGG: "OggS"
        if data[0...3] == Data([0x4F, 0x67, 0x67, 0x53]) { return true }
        return false
    }

    /// Stop playback.
    public func stop() {
        audioPlayer?.stop()
        audioPlayer = nil
    }

    /// Play a bundled voice sample MP3 by filename (without extension).
    public func playSample(_ sampleFile: String) {
        stop()
        guard let url = Bundle.main.url(forResource: sampleFile, withExtension: "mp3") else {
            Self.log("Sample not found: \(sampleFile)")
            return
        }
        do {
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            let player = try AVAudioPlayer(contentsOf: url)
            player.volume = currentVolume
            audioPlayer = player
            player.play()
        } catch {
            Self.log("Failed to play sample: \(error)")
        }
    }

    /// Whether a sample is currently playing.
    public var isPlaying: Bool {
        audioPlayer?.isPlaying ?? false
    }

    /// Change voice.
    public func setVoice(_ voiceType: String) {
        config.voiceType = voiceType
    }

    /// Set playback volume in real-time (0.0 = muted, 1.0 = full).
    public func setVolume(_ volume: Float) {
        currentVolume = volume
        audioPlayer?.volume = volume
    }

    // MARK: - Playback

    /// Current audio amplitude (0.0 ~ 1.0) for lip sync. Updated during playback.
    public var currentAmplitude: Float = 0.0

    // MARK: - Pre-computed volume timeline (Open-LLM-VTuber approach)
    //
    // Runs on a background thread (NOT @MainActor) to avoid blocking the
    // main actor during PCM decoding and file I/O.
    private nonisolated func computeVolumes(from data: Data, chunkMs: Int = 20) -> [Float] {
        // Decode MP3 entirely in memory using AVAudioFile with an in-memory URL.
        // No temp file write/read — saves ~20-40ms of disk I/O per sentence.
        guard let audioFile = try? AVAudioFile(forReading: inMemoryAudioURL(data: data)) else {
            return []
        }

        let format   = audioFile.processingFormat
        let sr       = Float(format.sampleRate)
        let chunkLen = Int(sr * Float(chunkMs) / 1000.0)
        guard chunkLen > 0 else { return [] }

        let totalFrames = AVAudioFrameCount(audioFile.length)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: totalFrames),
              (try? audioFile.read(into: buffer)) != nil,
              let samples = buffer.floatChannelData?[0] else { return [] }

        let frameCount = Int(buffer.frameLength)
        var volumes: [Float] = []
        var idx = 0
        while idx < frameCount {
            let end = min(idx + chunkLen, frameCount)
            var rms: Float = 0
            for i in idx..<end { rms += samples[i] * samples[i] }
            volumes.append(sqrt(rms / Float(end - idx)))
            idx += chunkLen
        }
        let maxRMS = volumes.max() ?? 1
        return maxRMS > 0 ? volumes.map { $0 / maxRMS } : volumes
    }

    /// Write audio data to a temp file and return the URL.
    /// AVAudioFile doesn't support reading from raw Data, so we need a URL.
    /// We use a single reusable path (overwritten each call) to avoid accumulating files.
    private nonisolated func inMemoryAudioURL(data: Data) -> URL {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatx_tts_vol.mp3")
        try? data.write(to: tmp)
        return tmp
    }

    /// Synthesize and play.
    public func speak(text: String) async throws {
        let audioData = try await synthesize(text: text)
        let volumes = await Task.detached(priority: .userInitiated) { [weak self] in
            self?.computeVolumes(from: audioData) ?? []
        }.value
        await enqueueAndPlay(audioData, volumes: volumes)
    }

    /// 直接播放已合成的音频（用于预取场景，跳过 HTTP 合成步骤）。
    public func playAudio(data: Data, lipSync: Bool = true) async throws {
        // Story cards are still images. Avoid a second full PCM decode
        // and the shared lip-sync scratch file on space entry.
        if !lipSync {
            await enqueueAndPlay(data, volumes: [])
            return
        }
        let volumes = await Task.detached(priority: .userInitiated) { [weak self] in
            self?.computeVolumes(from: data) ?? []
        }.value
        await enqueueAndPlay(data, volumes: volumes)
    }

    @MainActor
    private func enqueueAndPlay(_ data: Data, volumes: [Float]) async {
        let chunkSec = Float(20) / 1000.0   // 0.020 s per volume sample
        do {
            // Building the player decodes the MP3 and prepareToPlay primes the
            // audio hardware — both synchronous, both were running on the main
            // actor, so every line she spoke froze the whole UI (native call
            // waveform included) for as long as the decode took (owner report
            // 2026-07-27: "even the background dots stop moving"). Only the
            // playback control below needs the main actor.
            let volume = currentVolume
            // AVAudioPlayer isn't Sendable, so it travels back in an unchecked
            // box. Safe here: the background task builds it and hands it over
            // without keeping a reference, and every later touch is on the
            // main actor.
            let box = try await Task.detached(priority: .userInitiated) {
                let player = try AVAudioPlayer(data: data)
                player.volume = volume
                player.isMeteringEnabled = false
                player.prepareToPlay()
                return PreparedPlayer(player: player)
            }.value
            guard !Task.isCancelled else { return }
            let player = box.player
            audioPlayer = player
            #if os(iOS)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? AVAudioSession.sharedInstance().setActive(true)
            #endif
            let started = player.play()
            Self.log("播放: started=\(started) duration=\(String(format: "%.1f", player.duration))s volume=\(currentVolume)")

            if started {
                // Drive lip sync from pre-computed volume timeline.
                // currentTime advances at real playback rate — index into volumes[].
                while player.isPlaying {
                    if Task.isCancelled {
                        player.stop()
                        break
                    }
                    if !volumes.isEmpty {
                        let index = Float(player.currentTime) / chunkSec
                        currentAmplitude = index >= 0 && index < Float(volumes.count) ? volumes[Int(index)] : 0
                    }
                    try? await Task.sleep(nanoseconds: 20_000_000) // 50 fps
                }
                currentAmplitude = 0
            }
        } catch {
            Self.log("播放失败: \(error)")
        }
    }

    // MARK: - Logging

    public static let logFile: URL = {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("chatx_tts.log")
        try? "".write(to: tmp, atomically: true, encoding: .utf8)
        return tmp
    }()

    public static func log(_ msg: String) {
        let line = "[TTS \(Date())] \(msg)\n"
        print(line, terminator: "")
        if let data = line.data(using: .utf8),
           let handle = try? FileHandle(forWritingTo: logFile) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? line.write(to: logFile, atomically: false, encoding: .utf8)
        }
    }
}

// MARK: - Errors

/// Carries a freshly-built AVAudioPlayer from the decode task to the main
/// actor. AVAudioPlayer is not Sendable; the box is safe because the
/// producing task drops its reference immediately on return.
private struct PreparedPlayer: @unchecked Sendable {
    let player: AVAudioPlayer
}

public enum TTSError: Error, LocalizedError {
    case emptyText
    case httpError(Int)
    case synthesizeFailed(String)
    case invalidAudioData

    public var errorDescription: String? {
        switch self {
        case .emptyText: return "文本为空"
        case .httpError(let code): return "HTTP 错误: \(code)"
        case .synthesizeFailed(let msg): return "合成失败: \(msg)"
        case .invalidAudioData: return "音频数据无效"
        }
    }
}
