import XCTest
import ChatXCore
@testable import ChatXNetworking

final class DTOSerializationTests: XCTestCase {

    func test_chat_stream_request_round_trip_json() throws {
        let original = ChatStreamRequest(
            conversationId: UUID(),
            messages: [
                ChatMessageDTO(role: .user, content: "你好"),
                ChatMessageDTO(role: .assistant, content: "嗨~")
            ],
            modelTierLabel: .smart,
            webSearch: true,
            companionContext: CompanionContext(
                characterId: "seraphine",
                displayName: "Seraphine",
                relationshipStyle: "Slow-burn romance",
                promptProfile: "Mysterious, elegant, emotionally perceptive.",
                roomScene: "private_studio",
                voiceId: "seraphine_warm_low",
                memoryNamespace: "velora.companion.seraphine"
            )
        )
        let data = try JSONEncoder.iso8601().encode(original)
        let decoded = try JSONDecoder.iso8601().decode(ChatStreamRequest.self, from: data)
        XCTAssertEqual(original, decoded)
        XCTAssertEqual(decoded.companionContext?.memoryNamespace, "velora.companion.seraphine")
    }

    func test_companion_prompt_uses_current_character_context() {
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: "Who are you?")],
            modelTierLabel: .smart,
            companionContext: CompanionContext(
                characterId: "nyx",
                displayName: "Nyx",
                relationshipStyle: "Devoted romance",
                promptProfile: "Dark, devoted, protective, and playful.",
                roomScene: "moonlit_balcony",
                voiceId: "nyx_soft_dark",
                memoryNamespace: "velora.companion.nyx"
            )
        )

        let prompt = LLMSystemPrompts.systemPrompt(for: request)

        XCTAssertTrue(prompt.contains("You are Nyx inside Velora."))
        XCTAssertTrue(prompt.contains("Relationship style: Devoted romance."))
        XCTAssertTrue(prompt.contains("Dark, devoted, protective, and playful."))
        XCTAssertTrue(prompt.contains("Memory namespace: velora.companion.nyx."))
        XCTAssertFalse(prompt.contains("You are Aria inside Velora"))
    }

    func test_companion_prompt_includes_scoped_memories() {
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: "Do you remember my coffee?")],
            modelTierLabel: .smart,
            companionContext: CompanionContext(
                characterId: "celeste",
                displayName: "Celeste",
                relationshipStyle: "Gentle emotional intimacy",
                promptProfile: "Warm and grounded.",
                memoryNamespace: "velora.companion.celeste"
            ),
            memories: [
                MemoryItem(text: "The user prefers iced oat lattes in the morning.", source: .auto),
                MemoryItem(text: "The user likes quiet evening check-ins.", source: .user)
            ]
        )

        let prompt = LLMSystemPrompts.systemPrompt(for: request)

        XCTAssertTrue(prompt.contains("Memory namespace: velora.companion.celeste."))
        XCTAssertTrue(prompt.contains("The user prefers iced oat lattes in the morning."))
        XCTAssertTrue(prompt.contains("The user likes quiet evening check-ins."))
    }

    func test_image_request_aspect_ratios_match_design() {
        XCTAssertEqual(ImageGenerateRequest.AspectRatio.allCases.map(\.rawValue),
                       ["9:16", "16:9", "3:4", "1:1"])
    }

    func test_video_request_modes_match_design() {
        XCTAssertEqual(VideoSubmitRequest.Mode.allCases.map(\.rawValue), ["t2v", "i2v"])
        XCTAssertEqual(VideoSubmitRequest.Quality.allCases.map(\.rawValue), ["std", "pro"])
    }

    func test_google_ai_model_routing_matches_velora_stack() {
        XCTAssertEqual(LLMSystemPrompts.model(for: .fast), GoogleAIModel.gemini31FlashLite.rawValue)
        XCTAssertEqual(LLMSystemPrompts.model(for: .smart), GoogleAIModel.gemini3Flash.rawValue)

        let standardImage = ImageGenerateRequest(
            prompt: "portrait",
            style: "mature editorial",
            aspectRatio: .threeToFour,
            quality: .standard
        )
        XCTAssertEqual(standardImage.provider, .google)
        XCTAssertEqual(standardImage.model, .nanoBanana2Lite)

        let premiumImage = ImageGenerateRequest(
            prompt: "cover",
            style: "premium cinematic",
            aspectRatio: .nineToSixteen,
            quality: .hd
        )
        // Nano Banana 2 (non-lite) and Nano Banana Pro currently hang on this API key/project
        // (verified against the live Gemini API); Lite is the only tier that responds, so both
        // quality levels route to it until that's resolved upstream.
        XCTAssertEqual(premiumImage.model, .nanoBanana2Lite)

        let standardVideo = VideoSubmitRequest(prompt: "a quiet wave", quality: .standard)
        XCTAssertEqual(standardVideo.provider, .google)
        XCTAssertEqual(standardVideo.model, .veo31Lite)

        let premiumVideo = VideoSubmitRequest(prompt: "a warm greeting", quality: .pro)
        XCTAssertEqual(premiumVideo.model, .veo31Fast)
    }

    func test_video_request_encodes_cost_authorization() throws {
        let request = VideoSubmitRequest(
            prompt: "a quiet wave",
            durationSeconds: 10,
            quality: .pro,
            costAuthorization: .init(tier: "pro", creditBucket: "video_10s")
        )

        let data = try JSONEncoder.iso8601().encode(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cost = try XCTUnwrap(json["cost_authorization"] as? [String: Any])

        XCTAssertEqual(cost["tier"] as? String, "pro")
        XCTAssertEqual(cost["credit_bucket"] as? String, "video_10s")
        XCTAssertEqual(cost["client_cost_acknowledged"] as? Bool, true)
    }

    func test_image_request_encodes_cost_authorization() throws {
        let request = ImageGenerateRequest(
            prompt: "portrait",
            style: "mature editorial",
            aspectRatio: .threeToFour,
            quality: .standard,
            costAuthorization: .init(tier: "plus", creditBucket: "standard_image_monthly")
        )

        let data = try JSONEncoder.iso8601().encode(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cost = try XCTUnwrap(json["cost_authorization"] as? [String: Any])

        XCTAssertEqual(json["aspect_ratio"] as? String, "3:4")
        XCTAssertEqual(cost["tier"] as? String, "plus")
        XCTAssertEqual(cost["credit_bucket"] as? String, "standard_image_monthly")
        XCTAssertEqual(cost["client_cost_acknowledged"] as? Bool, true)
    }

    /// Regression: BackendImageService hand-builds its JSON body, and the
    /// face-lock flag once existed on the DTO but was never copied into
    /// that dictionary — every reference-image generation got a 403.
    func test_image_request_body_sends_reference_authorization_fields() {
        let withReference = ImageGenerateRequest(
            prompt: "portrait",
            style: "mature editorial",
            aspectRatio: .nineToSixteen,
            quality: .standard,
            costAuthorization: .init(tier: "pro", creditBucket: "standard_image_monthly"),
            inputImageB64: "aGVsbG8=",
            faceLockAuthorized: true,
            referenceAssetID: "f62fcfb8-dbc2-4ab8-b001-edd510649703.jpg"
        )
        let body = BackendImageService.requestBody(for: withReference, styledPrompt: "portrait")
        XCTAssertEqual(body["input_image"] as? String, "aGVsbG8=")
        XCTAssertEqual(body["face_lock_authorized"] as? Bool, true)
        XCTAssertEqual(body["reference_asset_id"] as? String, "f62fcfb8-dbc2-4ab8-b001-edd510649703.jpg")
        XCTAssertNotNil(body["cost_authorization"])

        let freeGeneration = ImageGenerateRequest(
            prompt: "portrait",
            style: "mature editorial",
            aspectRatio: .nineToSixteen,
            quality: .standard
        )
        let freeBody = BackendImageService.requestBody(for: freeGeneration, styledPrompt: "portrait")
        XCTAssertNil(freeBody["input_image"])
        XCTAssertNil(freeBody["face_lock_authorized"])
        XCTAssertNil(freeBody["reference_asset_id"])
    }

    func test_image_response_distinguishes_energy_shortage_from_other_payment_errors() {
        let lowEnergy = Data(#"{"code":40230,"message":"Not enough Energy."}"#.utf8)
        guard case .insufficientEnergy = BackendImageService.responseError(statusCode: 402, data: lowEnergy) else {
            return XCTFail("Expected an insufficient Energy error")
        }

        let missingAcknowledgment = Data(#"{"code":40210,"message":"Confirm the image cost before generation."}"#.utf8)
        guard case .httpError(402) = BackendImageService.responseError(statusCode: 402, data: missingAcknowledgment) else {
            return XCTFail("Expected a generic payment error")
        }
    }

    func test_tts_request_defaults_to_google_gemini_tts() {
        let request = TTSSynthesizeRequest(text: "Hi, I missed you.", voice: "Kore", speed: 1.0)

        XCTAssertEqual(request.provider, .google)
        XCTAssertEqual(request.model, .gemini25FlashTTS)
        XCTAssertEqual(request.format, "mp3")
    }
}

extension JSONEncoder {
    static func iso8601() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}
extension JSONDecoder {
    static func iso8601() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
