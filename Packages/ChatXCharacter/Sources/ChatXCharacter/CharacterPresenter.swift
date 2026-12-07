import Foundation
import ChatXCore

public typealias OutfitID = String
public typealias SceneID  = String

/// The single API surface for rendering Velora companions. Phase 1 ships `Portrait2DPresenter`;
/// Phase 2 swaps in `Realistic3DPresenter` (RealityKit + USDZ) without changing the
/// view-model layer (Requirement 5.2, Property 11).
public protocol CharacterPresenter: AnyObject, Sendable {

    /// Mood pill (Requirement 5.5).
    @MainActor func setMood(_ mood: Mood)

    /// Outfit selection (Requirement 5.12).
    @MainActor func setOutfit(_ outfit: OutfitID)

    /// Scene/background selection (Requirement 5.12).
    @MainActor func setScene(_ scene: SceneID)

    /// Idle micro-animations: breathing, blink, gaze shift (Requirement 5.3.2).
    @MainActor func playIdleAnimation()

    /// Speak the given transcript with mouth-shape sync (2D) or BlendShape weights (3D).
    @MainActor func playSpeakingAnimation(transcript: String)

    /// Drive ARKit blend shape weights from a streaming TTS amplitude or server visemes.
    /// 2D presenter ignores this call (Requirement 5.4.2 vs 5.3.3).
    @MainActor func setBlendShapeWeights(_ weights: [BlendShape: Float])

    /// Cancel all in-flight animations.
    @MainActor func stopAllAnimations()

    // Read state — used to preserve mood/outfit/scene across presenter switches
    // (Requirement 5.2.6, Property 11).
    var currentMood:   Mood? { get async }
    var currentOutfit: OutfitID? { get async }
    var currentScene:  SceneID? { get async }
}
