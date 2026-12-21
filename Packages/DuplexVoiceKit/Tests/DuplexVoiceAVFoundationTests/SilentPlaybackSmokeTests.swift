import DuplexVoiceApple
import DuplexVoiceKit
@testable import DuplexVoiceAVFoundation
import XCTest

/// Real-device smoke test: Apple TTS -> SpeechQueue -> AVAudioEngine output,
/// at zero volume so nothing is heard. It never opens the microphone.
/// Opt in with DVK_AUDIO_SMOKE=1 (CI machines may have no output device).
final class SilentPlaybackSmokeTests: XCTestCase {
    @MainActor
    func testSynthesizedSpeechPlaysToCompletionAndCanBeInterrupted() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DVK_AUDIO_SMOKE"] == "1",
                          "set DVK_AUDIO_SMOKE=1 to run against the real output device")
        let io = AVAudioEngineVoiceIO()
        io.outputVolume = 0
        let started = Date()
        let queue = SpeechQueue(synthesis: AppleSpeechSynthesisProvider(), output: io, language: "en-US")
        try await queue.accept(sequence: 1, text: "Neo sprite speech check. This is a second sentence.")
        try await queue.complete()
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertFalse(io.isCapturing, "playback must not open the microphone")
        XCTAssertGreaterThan(elapsed, 1.0, "completion must wait for real playback, not return early")

        let long = SpeechQueue(synthesis: AppleSpeechSynthesisProvider(), output: io, language: "zh-CN")
        try await long.accept(sequence: 1, text: "这是一段比较长的中文回复，用来测试打断。我们会在播放过程中停止它。")
        let waiter = Task { try await long.complete() }
        try await Task.sleep(nanoseconds: 700_000_000)
        let interruptedAt = Date()
        io.stopPlayback()
        await long.interrupt()
        do { try await waiter.value; XCTFail("interrupted speech reported as finished") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(interruptedAt), 0.5, "interruption must be immediate")
    }
}
