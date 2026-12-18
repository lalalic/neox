import CoreGraphics
import Foundation
import ImageIO
import Vision

/// The protected Studio accepts one browser-normalized still, never a stream
/// or a file path. Verify dimensions before asking ImageIO to decode pixels.
enum NeoSpriteStill {
    static let side = 480
    static let maxBytes = 1_048_576

    static func image(_ bytes: Data) -> CGImage? {
        guard bytes.count >= 33, bytes.count <= maxBytes,
              bytes.prefix(8).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == side,
              properties[kCGImagePropertyPixelHeight] as? Int == side else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
    }
}

/// In-memory, device-local fitting. Neither the image nor Vision's face points
/// are written or returned. This is visual geometry, not contrastive identity.
final class NeoSpriteFaceFitter: @unchecked Sendable {
    static let shared = NeoSpriteFaceFitter()

    enum Failure: Error { case invalid, busy, noFrontalFace }
    private let lock = NSLock()

    func fit(_ bytes: Data) throws -> NeoSpriteChibiProfile {
        guard lock.try() else { throw Failure.busy }
        defer { lock.unlock() }

        guard let image = NeoSpriteStill.image(bytes) else { throw Failure.invalid }
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        guard let faces = request.results, faces.count == 1, let face = faces.first,
              face.boundingBox.width >= 0.27, face.boundingBox.height >= 0.29,
              abs(face.yaw?.doubleValue ?? 0) <= 0.38,
              abs(face.roll?.doubleValue ?? 0) <= 0.25,
              let m = measurements(for: face) else { throw Failure.noFrontalFace }
        return .fit(m)
    }

    private func measurements(for face: VNFaceObservation) -> NeoSpriteChibiProfile.Measurements? {
        func horizontal(_ points: [CGPoint]) -> (width: CGFloat, mid: CGFloat)? {
            guard let lo = points.map(\.x).min(), let hi = points.map(\.x).max(), hi > lo else { return nil }
            return (hi - lo, (hi + lo) / 2)
        }

        guard let p = face.landmarks,
              let left = horizontal(p.leftEye?.normalizedPoints ?? []),
              let right = horizontal(p.rightEye?.normalizedPoints ?? []),
              let nose = horizontal(p.nose?.normalizedPoints ?? []),
              let mouth = horizontal(p.outerLips?.normalizedPoints ?? []),
              let outline = p.faceContour?.normalizedPoints,
              let contour = horizontal(outline.filter { (0.10...0.48).contains($0.y) }),
              let temple = horizontal(outline),
              let top = outline.map(\.y).max(), let base = outline.map(\.y).min(), top > base
        else { return nil }

        let contourAspect = temple.width / (top - base + 0.14)
        return .init(observedAspect: contourAspect * face.boundingBox.width / face.boundingBox.height,
                     eyeSpacing: abs(left.mid - right.mid), eyeWidth: (left.width + right.width) / 2,
                     lowerFaceWidth: contour.width, noseWidth: nose.width, mouthWidth: mouth.width)
    }
}
