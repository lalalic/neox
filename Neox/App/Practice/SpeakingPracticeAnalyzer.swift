import AVFoundation
import Foundation
import Speech
import Vision

/// Measures one recorded 口播 take entirely on the phone and returns a plain
/// snapshot for React Native: speech segments, loudness, pitch and face
/// samples. It never judges; the JS bundle scores the take.
enum SpeakingPracticeAnalyzer {
    struct Segment { let t: Double; let d: Double; let text: String; let conf: Double }
    struct Face { let t: Double; let present: Bool; let cx: Double; let cy: Double; let h: Double; let yaw: Double?; let roll: Double? }

    static func analyze(url: URL, attemptId: String, language: String) async -> [String: Any] {
        let asset = AVURLAsset(url: url)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let samples = (try? await monoSamples(asset)) ?? []
        async let faces = faceSamples(asset, duration: duration)
        async let speech = transcribe(url: url, asset: asset, duration: duration, language: language)
        let loudness = SpeakingPracticeSignal.loudness(samples)
        let pitch = SpeakingPracticeSignal.pitch(samples).map { ($0 * 10).rounded() / 10 }
        let (segments, onDevice, speechError) = await speech
        var result = snapshot(attemptId: attemptId, language: language, duration: duration, segments: segments,
                              loudness: loudness, pitch: pitch, faces: await faces, onDevice: onDevice)
        if let speechError { result["speechError"] = speechError }
        return result
    }

    static func snapshot(attemptId: String, language: String, duration: Double, segments: [Segment],
                         loudness: [Double], pitch: [Double], faces: [Face], onDevice: Bool) -> [String: Any] {
        let r = { (v: Double) in (v * 1000).rounded() / 1000 }
        return [
            "attemptId": attemptId,
            "language": language == "en" ? "en" : "zh",
            "durationSec": r(duration),
            "onDevice": onDevice,
            "segments": segments.map { ["t": r($0.t), "d": r($0.d), "text": $0.text, "conf": r($0.conf)] },
            "loudness": loudness.map { ($0 * 10).rounded() / 10 },
            "pitch": pitch,
            "faces": faces.map { face -> [String: Any] in
                ["t": r(face.t), "present": face.present, "cx": r(face.cx), "cy": r(face.cy), "h": r(face.h),
                 "yaw": face.yaw.map(r) as Any? ?? NSNull(), "roll": face.roll.map(r) as Any? ?? NSNull()]
            },
        ]
    }

    // MARK: Audio

    static func monoSamples(_ asset: AVAsset) async throws -> [Float] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SpeakingPracticeSignal.sampleRate,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            samples.append(contentsOf: chunk)
        }
        return samples
    }

    // MARK: Camera

    static func faceSamples(_ asset: AVAsset, duration: Double, every step: Double = 0.5) async -> [Face] {
        guard duration > 0, (try? await asset.loadTracks(withMediaType: .video).first) != nil else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        let times = stride(from: 0.0, to: duration, by: step).map { CMTime(seconds: $0, preferredTimescale: 600) }
        var faces: [Face] = []
        for await result in generator.images(for: times) {
            let t = CMTimeGetSeconds(result.requestedTime)
            guard let image = try? result.image else { faces.append(Face(t: t, present: false, cx: 0, cy: 0, h: 0, yaw: nil, roll: nil)); continue }
            faces.append(face(in: image, at: t))
        }
        return faces.sorted { $0.t < $1.t }
    }

    static func face(in image: CGImage, at t: Double) -> Face {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        guard let face = (request.results ?? []).max(by: { $0.boundingBox.height < $1.boundingBox.height }) else {
            return Face(t: t, present: false, cx: 0, cy: 0, h: 0, yaw: nil, roll: nil)
        }
        let box = face.boundingBox // normalized, origin bottom-left
        return Face(t: t, present: true, cx: Double(box.midX), cy: Double(1 - box.midY), h: Double(box.height),
                    yaw: face.yaw.map { $0.doubleValue }, roll: face.roll.map { $0.doubleValue })
    }

    // MARK: Speech

    /// On-device recognition has no length limit. Apple's server recognizer is
    /// limited to about a minute, so longer server takes are split into chunks.
    static func transcribe(url: URL, asset: AVAsset, duration: Double, language: String) async -> ([Segment], Bool, String?) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return ([], false, "没有语音识别权限") }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "en" ? "en-US" : "zh-CN")),
              recognizer.isAvailable else { return ([], false, "语音识别暂时不可用") }
        if recognizer.supportsOnDeviceRecognition {
            do { return (try await recognize(recognizer, url: url, onDevice: true, offset: 0), true, nil) }
            catch { /* The on-device model can be missing; fall back to Apple's service below. */ }
        }
        if duration <= 55 {
            do { return (try await recognize(recognizer, url: url, onDevice: false, offset: 0), false, nil) }
            catch { return ([], false, describe(error)) }
        }
        var all: [Segment] = []
        var lastError: String?
        var start = 0.0
        while start < duration {
            let length = min(50, duration - start)
            do {
                let chunk = try await exportAudio(asset, start: start, length: length)
                defer { try? FileManager.default.removeItem(at: chunk) }
                all += try await recognize(recognizer, url: chunk, onDevice: false, offset: start)
            } catch { lastError = describe(error) }
            start += length
        }
        return (all, false, all.isEmpty ? lastError : nil)
    }

    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "语音识别失败（\(e.domain) \(e.code)）"
    }

    private static func recognize(_ recognizer: SFSpeechRecognizer, url: URL, onDevice: Bool, offset: Double) async throws -> [Segment] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = onDevice
        request.taskHint = .dictation
        let once = ResumeOnce()
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<[Segment], Error>) in
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let segments = result.bestTranscription.segments.map {
                        Segment(t: $0.timestamp + offset, d: $0.duration, text: $0.substring, conf: Double($0.confidence))
                    }
                    if once.claim() { done.resume(returning: segments) }
                } else if let error {
                    // “No speech detected” is a valid, empty take.
                    if once.claim() { (error as NSError).code == 1110 ? done.resume(returning: []) : done.resume(throwing: error) }
                }
            }
        }
    }

    private static func exportAudio(_ asset: AVAsset, start: Double, length: Double) async throws -> URL {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("practice-chunk-\(UUID().uuidString).m4a")
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw CocoaError(.fileWriteUnknown) }
        export.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
        try await export.export(to: out, as: .m4a)
        return out
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}
