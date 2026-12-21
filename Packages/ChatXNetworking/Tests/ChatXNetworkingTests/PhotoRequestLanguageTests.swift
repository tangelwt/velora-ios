import XCTest
@testable import ChatXNetworking

/// Guards photo-request detection across every shipping language. The
/// Chinese patterns were simplified-only while the app ships Traditional,
/// and Portuguese was absent entirely — both meant a user asking for a photo
/// in their own language silently got nothing (owner report 2026-07-28).
final class PhotoRequestLanguageTests: XCTestCase {
    func test_all_six_shipping_languages() {
        let cases: [(String, [String])] = [
            ("繁中", ["發張照片給我", "再來一張", "換個姿勢", "我想看看妳", "拍張全身的", "妳長什麼樣"]),
            ("简中", ["发张照片给我", "再来一张", "换个姿势", "我想看看你"]),
            ("English", ["send me a photo", "another one", "change your pose", "full body", "I want to see you"]),
            // Non-native phrasing (owner 2026-12-20): possessive, plurals,
            // missing articles, please/pls, loose word order.
            ("English-non-native", ["give me your photos babe", "send your photo please", "your pics pls", "photo of you", "i want your photo", "can you send me some pics", "show me ur selfie"]),
            ("日本語", ["写真を送って", "自撮り見せて", "姿を見たい"]),
            ("한국어", ["사진 보내줘", "셀카 보여줘", "모습 보고 싶어"]),
            ("Español", ["mándame una foto", "quiero verte", "muéstrame una selfie"]),
            ("Português", ["me manda uma foto", "quero te ver", "mais uma foto", "corpo inteiro"]),
        ]
        for (lang, texts) in cases {
            for t in texts {
                XCTAssertTrue(PhotoRequestIntent.isExplicitRequest(t), "[\(lang)] 未命中: \(t)")
            }
        }
    }

    func test_negatives_all_languages() {
        let no = [
            "別再發照片了", "别发照片了", "don't send a picture",
            "写真は送らないで", "사진 보내지 마", "no me mandes fotos",
            "não me manda foto", "我想你了", "What are you doing?"
        ]
        for t in no {
            XCTAssertFalse(PhotoRequestIntent.isExplicitRequest(t), "不该命中却命中: \(t)")
        }
    }
}
