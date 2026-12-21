import DuplexVoiceKit
import XCTest
@testable import NeoY

/// Sprite speech now runs on DuplexVoiceKit's SpeechQueue (shared with Neo
/// Mobile). These tests use fake synthesis and output, so no audio plays.
@MainActor
final class DuplexVoiceSynthesizerTests: XCTestCase {
    private struct FakeSynthesis: SpeechSynthesisProvider {
        let log: SpokenLog
        func synthesize(_ text: String, language: String) -> AsyncThrowingStream<AudioFrame, Error> {
            log.append("\(language):\(text)")
            return AsyncThrowingStream { continuation in
                continuation.yield(AudioFrame(pcm16: Data(repeating: 0, count: 320), sampleRate: 16_000, channels: 1))
                continuation.finish()
            }
        }
    }

    final class SpokenLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func append(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
    }

    /// Plays instantly, or holds each phrase until released or stopped.
    private actor FakeOutput: SpeechAudioOutput {
        var hold = false
        var played = 0
        var stops = 0
        private var waiting: CheckedContinuation<Void, Error>?
        private var startedWaiters: [CheckedContinuation<Void, Never>] = []

        func setHold(_ value: Bool) { hold = value }

        func play(_ audio: AsyncThrowingStream<AudioFrame, Error>) async throws {
            for try await _ in audio {}
            played += 1
            let started = startedWaiters
            startedWaiters.removeAll()
            started.forEach { $0.resume() }
            guard hold else { return }
            try await withCheckedThrowingContinuation { waiting = $0 }
        }

        func waitUntilPlaying() async {
            if waiting != nil { return }
            await withCheckedContinuation { startedWaiters.append($0) }
        }

        func release() { waiting?.resume(); waiting = nil }

        func stop() async {
            stops += 1
            waiting?.resume(throwing: CancellationError())
            waiting = nil
        }
    }

    func testSeparateSpeakCallsPlayInOrderAndReportDelivery() async {
        let log = SpokenLog()
        let output = FakeOutput()
        let synth = DuplexVoiceSynthesizer(synthesis: FakeSynthesis(log: log), output: output)
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        var results: [Bool] = []
        synth.speak("Hello there.") { results.append($0); first.fulfill() }
        synth.speak("你好。") { results.append($0); second.fulfill() }
        await fulfillment(of: [first, second], timeout: 2, enforceOrder: true)
        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(log.all, ["en-US:Hello there.", "zh-CN:你好。"])
        let played = await output.played
        XCTAssertEqual(played, 2)
    }

    func testStopCancelsCurrentAndQueuedSpeechLikeStopSpeakingImmediate() async {
        let log = SpokenLog()
        let output = FakeOutput()
        await output.setHold(true)
        let synth = DuplexVoiceSynthesizer(synthesis: FakeSynthesis(log: log), output: output)
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        var results: [String: Bool] = [:]
        synth.speak("Long reply.") { results["first"] = $0; first.fulfill() }
        synth.speak("Queued reply.") { results["second"] = $0; second.fulfill() }
        await output.waitUntilPlaying()
        synth.stop()
        await fulfillment(of: [first, second], timeout: 2)
        XCTAssertEqual(results["first"], false)
        XCTAssertEqual(results["second"], false)
        XCTAssertEqual(log.all, ["en-US:Long reply."], "queued speech must not start after stop")

        // The synthesizer keeps working after an interruption.
        await output.setHold(false)
        let third = expectation(description: "third")
        synth.speak("Back again.") { XCTAssertTrue($0); third.fulfill() }
        await fulfillment(of: [third], timeout: 2)
    }

    func testControllerTracksSpeakingThroughDuplexSynthesizer() async {
        let output = FakeOutput()
        await output.setHold(true)
        let synth = DuplexVoiceSynthesizer(synthesis: FakeSynthesis(log: SpokenLog()), output: output)
        let controller = VoiceSessionController(synthesizer: synth)
        controller.speak("Sprite says hi.")
        XCTAssertTrue(controller.isSpeaking)
        await output.waitUntilPlaying()
        await output.release()
        for _ in 0..<50 where controller.isSpeaking { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(controller.isSpeaking)
    }

    func testLanguageFollowsTheText() {
        XCTAssertEqual(DuplexVoiceSynthesizer.language(for: "我来解释这个功能。"), "zh-CN")
        XCTAssertEqual(DuplexVoiceSynthesizer.language(for: "Let me explain."), "en-US")
    }
}
