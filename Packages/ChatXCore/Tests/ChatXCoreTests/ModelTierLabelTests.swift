import XCTest
@testable import ChatXCore

final class ModelTierLabelTests: XCTestCase {

    func test_required_tier_mapping_covers_every_case() {
        // Property 6: tier-based feature gate. Every label must declare its required tier.
        for label in ModelTierLabel.allCases {
            _ = label.requiredTier // would crash if mapping incomplete
        }
        // Plus was merged into Pro (owner decision 2026-07-15) — the tiers
        // that used to require Plus now require Pro.
        XCTAssertEqual(ModelTierLabel.fast.requiredTier, .free)
        XCTAssertEqual(ModelTierLabel.smart.requiredTier, .pro)
        XCTAssertEqual(ModelTierLabel.deep.requiredTier, .pro)
        XCTAssertEqual(ModelTierLabel.gpt4oMini.requiredTier, .free)
        XCTAssertEqual(ModelTierLabel.gpt4o.requiredTier, .pro)
        XCTAssertEqual(ModelTierLabel.claudeSonnet4.requiredTier, .pro)
        XCTAssertEqual(ModelTierLabel.gemini25Pro.requiredTier, .pro)
    }

    func test_cn_region_only_exposes_abstract_tiers() {
        // Property 29 (region brand-name hiding): CN region UI vocabulary must not include
        // provider brand strings.
        let cnLabels = ModelTierLabel.availableLabels(for: .cn)
        XCTAssertEqual(Set(cnLabels), [.fast, .smart, .deep])
        for label in cnLabels {
            let display = label.displayLabel
            for forbidden in ["DeepSeek", "GPT", "Claude", "Gemini", "OpenAI", "Anthropic", "Google"] {
                XCTAssertFalse(display.contains(forbidden), "CN display label leaked '\(forbidden)' in '\(display)'")
            }
        }
    }

    func test_global_region_exposes_brand_names() {
        let globalLabels = ModelTierLabel.availableLabels(for: .global)
        XCTAssertEqual(Set(globalLabels), [.gpt4oMini, .gpt4o, .claudeSonnet4, .gemini25Pro])
    }
}
