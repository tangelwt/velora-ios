import XCTest
import ChatXCore
@testable import ChatXCharacter

/// Property 11: CharacterPresenter switch preserves state.
/// "After configuring P₁ with (mood, outfit, scene) and switching to P₂, the public
/// state of P₂ equals the original triple."
///
/// We model the "switch" as the view-model's responsibility: it reads the current
/// triple from P₁ and pushes it to P₂. The presenters themselves only need to
/// faithfully accept and report the triple.
@MainActor
final class PresenterStatePreservationTests: XCTestCase {

    func test_property_11_round_trip_through_presenter_switch() async {
        for mood in Mood.allCases {
            for outfit in ["default", "winter", "casual"] {
                for scene in ["bedroom", "cafe", "library"] {
                    let p1 = MockCharacterPresenter()
                    p1.setMood(mood); p1.setOutfit(outfit); p1.setScene(scene)
                    // Allow async tasks scheduled inside the @MainActor methods to drain
                    await Task.yield()
                    try? await Task.sleep(nanoseconds: 1_000_000)

                    let m1 = await p1.currentMood
                    let o1 = await p1.currentOutfit
                    let s1 = await p1.currentScene

                    let p2 = MockCharacterPresenter()
                    if let m1 { p2.setMood(m1) }
                    if let o1 { p2.setOutfit(o1) }
                    if let s1 { p2.setScene(s1) }
                    try? await Task.sleep(nanoseconds: 1_000_000)

                    let m2 = await p2.currentMood
                    let o2 = await p2.currentOutfit
                    let s2 = await p2.currentScene
                    XCTAssertEqual(m2, mood)
                    XCTAssertEqual(o2, outfit)
                    XCTAssertEqual(s2, scene)
                }
            }
        }
    }
}
