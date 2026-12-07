import Foundation
import ChatXCore

/// In-memory implementation used by tests (Property 11) and SwiftUI previews.
/// Captures all state changes so we can assert post-conditions.
public final actor MockCharacterPresenter: CharacterPresenter {

    public private(set) var moodValue: Mood?
    public private(set) var outfitValue: OutfitID?
    public private(set) var sceneValue: SceneID?
    public private(set) var idlePlays = 0
    public private(set) var lastSpoken: String?
    public private(set) var lastBlendShapes: [BlendShape: Float] = [:]
    public private(set) var stopped = 0

    public init() {}

    public var currentMood: Mood?    { moodValue }
    public var currentOutfit: OutfitID? { outfitValue }
    public var currentScene: SceneID? { sceneValue }

    @MainActor public func setMood(_ mood: Mood) {
        Task { await self.setMoodValue(mood) }
    }
    @MainActor public func setOutfit(_ outfit: OutfitID) {
        Task { await self.setOutfitValue(outfit) }
    }
    @MainActor public func setScene(_ scene: SceneID) {
        Task { await self.setSceneValue(scene) }
    }
    @MainActor public func playIdleAnimation() {
        Task { await self.bumpIdle() }
    }
    @MainActor public func playSpeakingAnimation(transcript: String) {
        Task { await self.recordSpoken(transcript) }
    }
    @MainActor public func setBlendShapeWeights(_ weights: [BlendShape: Float]) {
        Task { await self.recordBlendShapes(weights) }
    }
    @MainActor public func stopAllAnimations() {
        Task { await self.bumpStop() }
    }

    // Internal mutators (actor-isolated)
    private func setMoodValue(_ m: Mood)       { self.moodValue = m }
    private func setOutfitValue(_ o: OutfitID) { self.outfitValue = o }
    private func setSceneValue(_ s: SceneID)   { self.sceneValue = s }
    private func bumpIdle()                    { self.idlePlays += 1 }
    private func recordSpoken(_ s: String)     { self.lastSpoken = s }
    private func recordBlendShapes(_ w: [BlendShape: Float]) { self.lastBlendShapes = w }
    private func bumpStop()                    { self.stopped += 1 }
}
