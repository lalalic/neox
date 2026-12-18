import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

/// One bounded owner request at a time, processed in memory by the OS.
/// The task has no filesystem, model gateway or third-party network access.
final class NeoSpriteForeground: @unchecked Sendable {
    static let shared = NeoSpriteForeground()
    static let side = 480
    static let maxBytes = 1_048_576
    enum Failure: Error { case invalid, busy, unavailable, noSubject }
    private let lock = NSLock()
    private var inUse = false

    func png(_ bytes: Data) throws -> Data {
        guard bytes.count >= 33, bytes.count <= Self.maxBytes,
              bytes.prefix(8).elementsEqual([137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == Self.side,
              properties[kCGImagePropertyPixelHeight] as? Int == Self.side else { throw Failure.invalid }
        guard #available(macOS 14.0, *) else { throw Failure.unavailable }
        lock.lock()
        if inUse { lock.unlock(); throw Failure.busy }
        inUse = true
        lock.unlock()
        defer {
            lock.lock()
            inUse = false
            lock.unlock()
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw Failure.invalid }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        // Ambiguous foregrounds should not silently return someone's other subject.
        guard let observation = request.results?.first, observation.allInstances.count == 1
        else { throw Failure.noSubject }
        let mask = CIImage(cvPixelBuffer: try observation.generateScaledMaskForImage(
            forInstances: observation.allInstances, from: handler))
        let foreground = CIImage(cgImage: image)
        let output = foreground.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: foreground.extent),
            kCIInputMaskImageKey: mask
        ]).cropped(to: foreground.extent)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let data = CIContext().pngRepresentation(of: output, format: .RGBA8, colorSpace: colorSpace),
              data.count <= Self.maxBytes else { throw Failure.unavailable }
        return data
    }
}
