import XCTest
@testable import RecordingPlanKit

final class RecordingPlanKitTests: XCTestCase {
    func testDecodesVersion1AndVersion2Plans() throws {
        let v1 = #"{"tour_id":"t1","title":"Old","shots":[{"id":"a","title":"A","script":"hi"}]}"#
        let old = try JSONDecoder().decode(CaptureTourManifest.self, from: Data(v1.utf8)).validated()
        XCTAssertEqual(old.version, 1)
        XCTAssertEqual(old.shots[0].captureKind, "camera")

        let v2 = #"""
        {"version":2,"tour_id":"webhelm-market","title":"WebHelm","language":"zh",
         "shots":[{"id":"non-intrusive-capture-01","title":"Keep working","kind":"screen",
                   "script":["第一句。","第二句。"],"actions":["打开页面"],"target_duration_s":30}]}
        """#
        let plan = try JSONDecoder().decode(CaptureTourManifest.self, from: Data(v2.utf8)).validated()
        XCTAssertEqual(plan.shots[0].scriptLines, ["第一句。", "第二句。"])
        XCTAssertTrue(plan.shots[0].recordsScreen)
        XCTAssertEqual(plan.speechLanguage, "zh")
    }

    func testExistingCapturesRoundTrip() throws {
        let raw = #"""
        {"version":2,"tour_id":"p","title":"P","shots":[{"id":"a","title":"A","kind":"screen",
          "existing":[{"capture_id":"a","status":"VERIFIED","status_label":"已验证","video":"../capture/a.mp4",
                       "preview":"../../run/evidence/preview.mp4","duration_s":30.5}]}]}
        """#
        let plan = try JSONDecoder().decode(CaptureTourManifest.self, from: Data(raw.utf8)).validated()
        let item = try XCTUnwrap(plan.shots[0].existing?.first)
        XCTAssertEqual(item.source, "auto_capture")
        XCTAssertTrue(item.hasFootage)
        XCTAssertEqual(item.durationS, 30.5)
        let again = try JSONDecoder().decode(CaptureTourManifest.self, from: JSONEncoder().encode(plan))
        XCTAssertEqual(again, plan)
    }

    func testRejectsUnsafeIDsAndKinds() {
        let bad = CaptureTourManifest(tourID: "../x", title: "T", shots: [CaptureShot(id: "a", title: "A")])
        XCTAssertThrowsError(try bad.validated())
        let kind = CaptureTourManifest(tourID: "ok", title: "T", shots: [CaptureShot(id: "a", title: "A", kind: "movie")])
        XCTAssertThrowsError(try kind.validated())
        let dup = CaptureTourManifest(tourID: "ok", title: "T", shots: [CaptureShot(id: "a", title: "A"), CaptureShot(id: "a", title: "B")])
        XCTAssertThrowsError(try dup.validated())
    }

    func testMetrics() {
        XCTAssertEqual(SpeechMetrics.units("你好 WebHelm 世界", language: "zh"), 5)
        XCTAssertEqual(SpeechMetrics.fillers("嗯就是然后呃嗯", language: "zh"), .init(interjections: 3, habits: 2))
        XCTAssertEqual(SpeechMetrics.fillers("um so like you know", language: "en").total, 3)
        XCTAssertGreaterThan(SpeechMetrics.recall(reference: "我让它准备一篇笔记", transcript: "嗯我让它准备一篇笔记吧", language: "zh"), 0.99)
        XCTAssertLessThan(SpeechMetrics.recall(reference: "我让它准备一篇笔记", transcript: "今天天气不错", language: "zh"), 0.2)
        let p = SpeechMetrics.scriptProgress(lines: ["你继续工作", "AI 去完成任务", "结果会回来"],
                                             transcript: "你继续工作 AI去完成任务", language: "zh")
        XCTAssertEqual(p.current, 2)
    }

    private func shot(_ lines: [String], kind: String = "camera", target: Double? = 20) -> CaptureShot {
        CaptureShot(id: "s", title: "S", kind: kind, script: lines.joined(separator: "\n"), targetDurationS: target)
    }

    private func segments(_ text: String, from: Double, every: Double) -> [TakeMeasurement.Segment] {
        text.map(String.init).enumerated().map { .init(t: from + Double($0.offset) * every, d: every * 0.8, text: $0.element) }
    }

    func testGoodTakeIsKept() {
        let lines = ["你继续工作，AI 去完成任务。", "它在后台打开页面，不抢你的鼠标。", "做完了把结果交回来。"]
        let said = "你继续工作AI去完成任务它在后台打开页面不抢你的鼠标做完了把结果交回来"
        let m = TakeMeasurement(durationS: 11, transcript: said, segments: segments(said, from: 0.8, every: 0.26),
                                loudnessDB: Array(repeating: -22, count: 22), peakDB: -6, speechAvailable: true)
        let e = TakeEvaluator.evaluate(m, shot: shot(lines, target: 12), language: "zh")
        XCTAssertEqual(e.verdict, "keep", "\(e.issues)")
        XCTAssertGreaterThanOrEqual(e.score, 85)
        XCTAssertTrue(e.strengths.contains("台词都说到了。"))
    }

    func testMissedScriptAndQuietAskForRetake() {
        let lines = ["你继续工作，AI 去完成任务。", "它在后台打开页面，不抢你的鼠标。", "做完了把结果交回来。"]
        let said = "嗯你继续工作嗯呃嗯"
        let m = TakeMeasurement(durationS: 10, transcript: said, segments: segments(said, from: 1, every: 0.5),
                                loudnessDB: Array(repeating: -45, count: 20), speechAvailable: true)
        let e = TakeEvaluator.evaluate(m, shot: shot(lines), language: "zh")
        XCTAssertEqual(e.verdict, "retake")
        XCTAssertTrue(e.issues.contains { $0.code == "script_missed" })
        XCTAssertTrue(e.issues.contains { $0.code == "quiet" })
        XCTAssertTrue(e.summary.hasPrefix("建议重来"))
    }

    func testNoSpeechAndSilentScreenShot() {
        let m = TakeMeasurement(durationS: 15, transcript: "", segments: [], loudnessDB: Array(repeating: -70, count: 30), speechAvailable: true)
        XCTAssertEqual(TakeEvaluator.evaluate(m, shot: shot(["说一句话。"]), language: "zh").issues.first?.code, "no_speech")
        // A screen shot with no script is judged on length only.
        let silent = TakeEvaluator.evaluate(m, shot: shot([], kind: "screen", target: 15), language: "zh")
        XCTAssertEqual(silent.verdict, "keep", "\(silent.issues)")
    }

    func testScriptFillersDoNotCount() {
        let lines = ["就是这样，然后它就完成了，就是这么简单，然后我们看结果。"]
        let said = "就是这样然后它就完成了就是这么简单然后我们看结果"
        let m = TakeMeasurement(durationS: 9, transcript: said, segments: segments(said, from: 0.5, every: 0.3),
                                loudnessDB: Array(repeating: -20, count: 18), speechAvailable: true)
        let e = TakeEvaluator.evaluate(m, shot: shot(lines, target: 9), language: "zh")
        XCTAssertFalse(e.issues.contains { $0.code == "fillers" }, "\(e.issues)")
    }
}
