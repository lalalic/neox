import XCTest
@testable import NeoxApp

@MainActor
final class SpeakingPracticeTests: XCTestCase {
    private func tone(_ hz: Double, seconds: Double, amplitude: Float = 0.3) -> [Float] {
        let n = Int(SpeakingPracticeSignal.sampleRate * seconds)
        return (0..<n).map { amplitude * Float(sin(2 * Double.pi * hz * Double($0) / SpeakingPracticeSignal.sampleRate)) }
    }

    func testPitchTracksAVoicedToneAndIgnoresSilence() {
        let samples = tone(180, seconds: 1) + [Float](repeating: 0, count: 16_000)
        let pitch = SpeakingPracticeSignal.pitch(samples)
        let voiced = pitch.prefix(8).filter { $0 > 0 }
        XCTAssertGreaterThanOrEqual(voiced.count, 7)
        for hz in voiced { XCTAssertEqual(hz, 180, accuracy: 4) }
        XCTAssertTrue(pitch.suffix(5).allSatisfy { $0 == 0 })
    }

    func testLoudnessReportsDBFSPerHalfSecond() {
        let loud = SpeakingPracticeSignal.loudness(tone(200, seconds: 0.5, amplitude: 0.5))
        XCTAssertEqual(loud.count, 1)
        XCTAssertEqual(loud[0], 20 * log10(0.5 / 2.squareRoot()), accuracy: 0.2)
        XCTAssertEqual(SpeakingPracticeSignal.loudness([Float](repeating: 0, count: 8_000)), [-100])
    }

    func testLiveCounterMatchesTheJavaScriptRules() {
        let zh = SpeakingPracticeLiveCounter(fillers: ["嗯", "就是", "就是说", "那个"], english: false)
        XCTAssertEqual(zh.fillerCount("嗯就是说我觉得就是那个"), 4)
        XCTAssertEqual(zh.units("我用 AI 写代码"), 6)
        XCTAssertEqual(zh.pace(String(repeating: "我", count: 40), speakingSeconds: 10), 240)
        XCTAssertEqual(zh.pace("我", speakingSeconds: 1), 0)
        let en = SpeakingPracticeLiveCounter(fillers: ["um", "like", "you know"], english: true)
        XCTAssertEqual(en.fillerCount("Um, I like it, you know, likely unlike um"), 4)
        XCTAssertEqual(en.units("I don't know AI"), 4)
    }

    func testRecordingConfigParsesBoundedBridgePayload() throws {
        let cues = #"{"sections":[{"title":"钩子","prompt":"一句话","seconds":9},{"title":"观点","prompt":"p","seconds":15}],"points":["山水"]}"#
        let config = try XCTUnwrap(SpeakingPracticeConfig(payload: [
            "topic": "家乡", "language": "zh", "seconds": 60, "cues": cues,
            "fillers": #"["嗯"]"#, "paceMin": 190, "paceMax": 280, "paceUnit": "字/分",
        ]))
        XCTAssertEqual(config.cues.count, 2)
        XCTAssertEqual(config.cueIndex(at: 0), 0)
        XCTAssertEqual(config.cueIndex(at: 10), 1)
        XCTAssertEqual(config.cueIndex(at: 999), 1)
        XCTAssertEqual(config.points, ["山水"])
        XCTAssertNil(SpeakingPracticeConfig(payload: ["topic": "", "cues": cues]))
        XCTAssertNil(SpeakingPracticeConfig(payload: ["topic": "x", "cues": "not json"]))
        XCTAssertEqual(SpeakingPracticeConfig(payload: ["topic": "x", "cues": "{}", "seconds": 9999])?.seconds, 180)
    }

    func testSnapshotIsPlainJSONForReactNative() throws {
        let snapshot = SpeakingPracticeAnalyzer.snapshot(
            attemptId: "7f0c6a52-1f0e-4a4c-9a55-2b8a6f8c9d01", language: "zh", duration: 12.3456,
            segments: [.init(t: 1, d: 0.5, text: "你好", conf: 0.9)], loudness: [-20.04], pitch: [180],
            faces: [.init(t: 0, present: true, cx: 0.5, cy: 0.4, h: 0.3, yaw: nil, roll: 0.1)], onDevice: true)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(snapshot))
        XCTAssertEqual(snapshot["durationSec"] as? Double, 12.346)
        let face = try XCTUnwrap((snapshot["faces"] as? [[String: Any]])?.first)
        XCTAssertTrue(face["yaw"] is NSNull)
    }

    func testStoreKeepsScoresOnlyAndRejectsBadIDs() {
        let store = SpeakingPracticeStore()
        store.clearHistory()
        store.save(entryJSON: #"{"id":"7f0c6a52-1f0e-4a4c-9a55-2b8a6f8c9d01","overall":80}"#)
        store.save(entryJSON: #"{"id":"../etc","overall":1}"#)
        XCTAssertEqual(store.history.count, 1)
        XCTAssertNil(store.recordingURL("../../secret"))
        XCTAssertEqual(store.recordingURL("7F0C6A52-1F0E-4A4C-9A55-2B8A6F8C9D01")?.lastPathComponent, "7f0c6a52-1f0e-4a4c-9a55-2b8a6f8c9d01.mov")
        store.clearHistory()
    }
}
