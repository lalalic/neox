import AVFoundation
import DuplexVoiceKit
import Foundation

/// Converts between DuplexVoiceKit's interleaved PCM16 frames and the
/// float buffers that AVAudioEngine plays and captures.
public struct PCMConverter {
    public let input: AVAudioFormat
    public let output: AVAudioFormat
    private let converter: AVAudioConverter

    public init(frame: AudioFrame, output: AVAudioFormat) throws {
        guard frame.sampleRate > 0, frame.channels > 0,
              let input = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                        sampleRate: Double(frame.sampleRate),
                                        channels: AVAudioChannelCount(frame.channels),
                                        interleaved: true),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw AVAudioEngineVoiceIOError.invalidAudioFrame
        }
        self.input = input
        self.output = output
        self.converter = converter
    }

    public func matches(_ frame: AudioFrame) -> Bool {
        Double(frame.sampleRate) == input.sampleRate && AVAudioChannelCount(frame.channels) == input.channelCount
    }

    /// One frame in, one output buffer out (resampled and down/up-mixed).
    public func convert(_ frame: AudioFrame) throws -> AVAudioPCMBuffer {
        let bytesPerFrame = 2 * Int(input.channelCount)
        guard matches(frame), !frame.pcm16.isEmpty, frame.pcm16.count % bytesPerFrame == 0 else {
            throw AVAudioEngineVoiceIOError.invalidAudioFrame
        }
        let frames = AVAudioFrameCount(frame.pcm16.count / bytesPerFrame)
        guard let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames),
              let samples = source.int16ChannelData?.pointee else {
            throw AVAudioEngineVoiceIOError.invalidAudioFrame
        }
        frame.pcm16.withUnsafeBytes { raw in
            if let base = raw.baseAddress { memcpy(samples, base, frame.pcm16.count) }
        }
        source.frameLength = frames
        let ratio = output.sampleRate / input.sampleRate
        let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 32
        guard let destination = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
            throw AVAudioEngineVoiceIOError.conversionFailed
        }
        let feed = OneShotInput(source)
        var error: NSError?
        let status = converter.convert(to: destination, error: &error, withInputFrom: feed.block)
        if status == .error { throw error ?? AVAudioEngineVoiceIOError.conversionFailed }
        return destination
    }

    /// First channel of a captured buffer as mono PCM16. Voice-processed input
    /// on macOS can report extra channels; channel 0 is the processed signal.
    public static func monoPCM16(_ buffer: AVAudioPCMBuffer) -> AudioFrame? {
        let frames = Int(buffer.frameLength)
        let format = buffer.format
        guard frames > 0, format.channelCount > 0, format.sampleRate > 0 else { return nil }
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        var samples = [Int16](repeating: 0, count: frames)
        if let channels = buffer.floatChannelData {
            let source = channels[0]
            for index in 0..<frames {
                let value = source[index * stride]
                samples[index] = Int16(max(-32768, min(32767, (value * 32767).rounded())))
            }
        } else if let channels = buffer.int16ChannelData {
            let source = channels[0]
            for index in 0..<frames { samples[index] = source[index * stride] }
        } else {
            return nil
        }
        return AudioFrame(pcm16: samples.withUnsafeBytes { Data($0) },
                          sampleRate: Int(format.sampleRate), channels: 1)
    }
}

/// AVAudioConverter pulls input through a callback; hand over one buffer once.
private final class OneShotInput {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    var block: AVAudioConverterInputBlock {
        { [self] _, status in
            guard let next = buffer else {
                status.pointee = .noDataNow
                return nil
            }
            buffer = nil
            status.pointee = .haveData
            return next
        }
    }
}
