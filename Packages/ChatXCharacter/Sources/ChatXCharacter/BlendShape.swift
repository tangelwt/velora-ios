import Foundation

/// ARKit-style facial blend shape vocabulary used to drive companion lip-sync.
public enum BlendShape: String, Sendable, Hashable, CaseIterable {
    case jawOpen
    case mouthClose
    case mouthSmileLeft  = "mouthSmile_L"
    case mouthSmileRight = "mouthSmile_R"
    case eyeBlinkLeft    = "eyeBlink_L"
    case eyeBlinkRight   = "eyeBlink_R"
    case browDownLeft    = "browDown_L"
    case browDownRight   = "browDown_R"
}
