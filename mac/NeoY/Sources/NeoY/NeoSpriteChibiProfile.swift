import Foundation
import CoreGraphics

/// Small visual-only parameters for a Q-style model. These are not a face
/// embedding and are not used to identify or compare people.
struct NeoSpriteChibiProfile: Equatable, Sendable {
    let headWidth: CGFloat
    let eyeSpacing: CGFloat
    let eyeSize: CGFloat
    let lowerFace: CGFloat
    let noseWidth: CGFloat
    let mouthWidth: CGFloat

    static let standard = Self(headWidth: 1, eyeSpacing: 1, eyeSize: 1, lowerFace: 1, noseWidth: 1, mouthWidth: 1)

    struct Measurements {
        // Values are normalized relative to the single Vision face bounding box.
        let observedAspect: CGFloat
        let eyeSpacing: CGFloat
        let eyeWidth: CGFloat
        let lowerFaceWidth: CGFloat
        let noseWidth: CGFloat
        let mouthWidth: CGFloat
    }

    static func fit(_ input: Measurements) -> Self {
        func fitRatio(_ value: CGFloat, around center: CGFloat, strength: CGFloat, limit: CGFloat) -> CGFloat {
            guard value.isFinite, value > 0 else { return 1 }
            return min(1 + limit, max(1 - limit, 1 + strength * (value / center - 1)))
        }
        return .init(
            headWidth: fitRatio(input.observedAspect, around: 0.78, strength: 0.65, limit: 0.17),
            eyeSpacing: fitRatio(input.eyeSpacing, around: 0.40, strength: 0.60, limit: 0.18),
            eyeSize: fitRatio(input.eyeWidth, around: 0.16, strength: 0.43, limit: 0.14),
            lowerFace: fitRatio(input.lowerFaceWidth, around: 0.66, strength: 0.60, limit: 0.18),
            noseWidth: fitRatio(input.noseWidth, around: 0.22, strength: 0.50, limit: 0.20),
            mouthWidth: fitRatio(input.mouthWidth, around: 0.34, strength: 0.58, limit: 0.18)
        )
    }
}
