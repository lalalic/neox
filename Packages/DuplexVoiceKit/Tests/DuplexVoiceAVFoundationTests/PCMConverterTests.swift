import AVFoundation
import DuplexVoiceKit
@testable import DuplexVoiceAVFoundation
import XCTest

final class PCMConverterTests: XCTestCase {
    private func tone(rate: Int, channels: Int, frames: Int) -> AudioFrame {
        var samples = [Int16]()
        for index in 0..<frames {
            let value = Int16(sin(Double(index) * 2 * .pi * 440 / Double(rate)) * 12_000)
            for _ in 0..<channels { samples.append(value) }
        }
        return AudioFrame(pcm16: samples.withUnsafeBytes { Data($0) }, sampleRate: rate, channels: channels)
    }

    func testSpeechFrameIsResampledToPlaybackFormat() throws {
        let frame = tone(rate: 22_050, channels: 1, frames: 2_205) // 100 ms
        let converter = try PCMConverter(frame: frame, output: AVAudioEngineVoiceIO.playbackFormat)
        let buffer = try converter.convert(frame)
        XCTAssertEqual(buffer.format.sampleRate, 48_000)
        XCTAssertEqual(buffer.format.channelCount, 1)
        // Resampler latency may hold back a few samples; most of 100 ms arrives.
        XCTAssertGreaterThan(Int(buffer.frameLength), 4_000)
        XCTAssertLessThanOrEqual(Int(buffer.frameLength), 4_832)
        let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.2, "audio must survive conversion")
    }

    func testFormatChangeIsDetectedAndBadFramesAreRejected() throws {
        let mono = tone(rate: 24_000, channels: 1, frames: 240)
        let converter = try PCMConverter(frame: mono, output: AVAudioEngineVoiceIO.playbackFormat)
        XCTAssertTrue(converter.matches(mono))
        XCTAssertFalse(converter.matches(tone(rate: 22_050, channels: 1, frames: 10)))
        XCTAssertFalse(converter.matches(tone(rate: 24_000, channels: 2, frames: 10)))
        let odd = AudioFrame(pcm16: Data([1, 2, 3]), sampleRate: 24_000, channels: 1)
        XCTAssertThrowsError(try converter.convert(odd))
        XCTAssertThrowsError(try PCMConverter(frame: AudioFrame(pcm16: Data(), sampleRate: 0, channels: 1),
                                              output: AVAudioEngineVoiceIO.playbackFormat))
    }

    func testCapturedFloatBufferBecomesMonoPCM16FromFirstChannel() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                 channels: 2, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let left: [Float] = [0, 0.5, -0.5, 1.0]
        for index in 0..<4 {
            buffer.floatChannelData![0][index] = left[index]
            buffer.floatChannelData![1][index] = 0.9
        }
        let frame = try XCTUnwrap(PCMConverter.monoPCM16(buffer))
        XCTAssertEqual(frame.sampleRate, 48_000)
        XCTAssertEqual(frame.channels, 1)
        let values = frame.pcm16.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(values, [0, 16_384, -16_384, 32_767])
    }

    func testPlaybackCompletionResumesWhetherSignalledBeforeOrAfterWaiting() async {
        let early = PlaybackCompletion()
        early.signal()
        await early.wait()
        let late = PlaybackCompletion()
        Task { late.signal() }
        await late.wait()
    }

    func testCaptureFanoutHandsFramesOnlyToTheNewestTurn() async throws {
        let fanout = CaptureFanout()
        let first = fanout.open()
        let second = fanout.open() // finishes the first turn
        fanout.yield(tone(rate: 16_000, channels: 1, frames: 4))
        fanout.close()
        var firstCount = 0
        for try await _ in first { firstCount += 1 }
        var secondCount = 0
        for try await _ in second { secondCount += 1 }
        XCTAssertEqual(firstCount, 0)
        XCTAssertEqual(secondCount, 1)
    }

    @MainActor
    func testOutputOnlyIOStartsWithoutTouchingTheMicrophone() {
        let io = AVAudioEngineVoiceIO()
        XCTAssertFalse(io.isCapturing)
        io.stopCapture() // safe with no graph
        io.stopPlayback()
        XCTAssertFalse(io.voiceProcessingEnabled)
    }
}
