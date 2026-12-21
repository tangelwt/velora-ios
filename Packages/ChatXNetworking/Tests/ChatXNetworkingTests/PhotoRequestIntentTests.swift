import XCTest
import ChatXCore
@testable import ChatXNetworking

final class PhotoRequestIntentTests: XCTestCase {
    func test_accepts_explicit_character_photo_requests_with_time_and_scene_context() {
        let requests = [
            "想看看你今天早上刚起床的样子",
            "发一张你现在穿这套衣服的照片给我",
            "发张照片给我",
            "再来一张",
            "全身照",
            "想看你的照片",
            "give me your photos babe",
            "Show me what you looked like at the beach yesterday",
            "지금 네 모습을 사진으로 보여줘",
            "子どもの頃の姿を見せて",
            "Muéstrame una foto tuya esta noche"
        ]

        for request in requests {
            XCTAssertTrue(PhotoRequestIntent.isExplicitRequest(request), request)
        }
    }

    func test_rejects_normal_chat_and_non_visual_uses_of_see() {
        let messages = [
            "你今天过得怎么样？",
            // Regression (owner report 2026-12-21): framing words and
            // past-tense photo mentions are not requests.
            "全身都酸，今天累坏了",
            "昨天看了你的照片，挺好看的",
            "你现在在做什么？",
            "我想看你说的那部电影",
            "I miss you. What are you doing?",
            "오늘 하루 어땠어?",
            "今日は何をしていたの？"
        ]

        for message in messages {
            XCTAssertFalse(PhotoRequestIntent.isExplicitRequest(message), message)
        }
    }

    func test_rejects_negated_photo_requests() {
        let messages = [
            "不要再给我发照片了",
            "Don't send me a photo",
            "写真はいらない",
            "사진은 보내지 마"
        ]

        for message in messages {
            XCTAssertFalse(PhotoRequestIntent.isExplicitRequest(message), message)
        }
    }

    func test_prompt_permission_uses_only_latest_user_turn() {
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [
                ChatMessageDTO(role: .user, content: "发张照片给我"),
                ChatMessageDTO(role: .assistant, content: "刚刚发给你了。"),
                ChatMessageDTO(role: .user, content: "你今天心情怎么样？")
            ],
            modelTierLabel: .smart,
            companionContext: CompanionContext(characterId: "haru", displayName: "Haru")
        )

        let prompt = LLMSystemPrompts.systemPrompt(for: request)

        XCTAssertTrue(prompt.contains("Current turn photo permission: FORBIDDEN."))
    }

    func test_prompt_allows_current_explicit_photo_request() {
        let request = ChatStreamRequest(
            conversationId: UUID(),
            messages: [ChatMessageDTO(role: .user, content: "我想看看你小时候的样子")],
            modelTierLabel: .smart,
            companionContext: CompanionContext(characterId: "haru", displayName: "Haru")
        )

        let prompt = LLMSystemPrompts.systemPrompt(for: request)

        XCTAssertTrue(prompt.contains("Current turn photo permission: ALLOWED."))
    }
}
