import RecordingPlanKit
import XCTest
@testable import NeoY

@MainActor
final class RecordingPlanStoreTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("recording-plan-tests-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "recording-plan-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func plan(_ shots: [CaptureShot]) -> CaptureTourManifest {
        CaptureTourManifest(tourID: "demo-plan", title: "Demo", shots: shots)
    }

    func testPlanTakesDecisionsAndResume() throws {
        let store = CaptureTourStore(root: root, defaults: defaults)
        let a = CaptureShot(id: "a", title: "A", kind: "screen", script: "第一句。", targetDurationS: 10)
        let b = CaptureShot(id: "b", title: "B", kind: "camera")
        try store.start(plan([a, b]))
        XCTAssertEqual(store.session?.currentShotID, "a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.planURL("demo-plan").path))

        let files = try store.nextTakeFiles(for: a)
        XCTAssertEqual(files.number, 1)
        XCTAssertEqual(files.relative, ["takes/a/take-1.mov"])
        try Data("x".utf8).write(to: files.main)
        let m = TakeMeasurement(durationS: 9, transcript: "第一句", segments: [.init(t: 0.5, d: 1, text: "第一句")],
                                loudnessDB: [-20, -21], speechAvailable: true)
        let e = TakeEvaluator.evaluate(m, shot: a, language: "zh")
        store.addTake(shot: a, number: files.number, files: files.relative, measurement: m, evaluation: e)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.directory("demo-plan").appendingPathComponent("takes/a/take-1.json").path))
        XCTAssertEqual(try store.nextTakeFiles(for: a).number, 2)
        XCTAssertEqual(try store.nextTakeFiles(for: CaptureShot(id: "c", title: "C", kind: "screen_camera")).relative.count, 2)

        store.keep(shotID: "a", take: 1)
        XCTAssertEqual(store.status(of: "a"), "kept")
        XCTAssertEqual(store.session?.currentShotID, "b")
        store.skip(shotID: "b")
        XCTAssertEqual(store.session?.state, "completed")

        let status = try JSONSerialization.jsonObject(with: Data(store.statusJSON().utf8)) as? [String: Any]
        XCTAssertEqual(status?["kept"] as? Int, 1)
        XCTAssertEqual(status?["skipped"] as? Int, 1)
        let shots = status?["shots"] as? [[String: Any]]
        XCTAssertEqual((shots?.first?["kept_take"] as? [String: Any])?["take"] as? Int, 1)

        // A new store resumes the same plan and progress from disk.
        let reopened = CaptureTourStore(root: root, defaults: defaults)
        XCTAssertEqual(reopened.plan?.tourID, "demo-plan")
        XCTAssertEqual(reopened.takes(for: "a").count, 1)

        // Editing: add, move, delete; decisions for removed shots go away, takes stay.
        let added = reopened.addShot(after: "a")
        XCTAssertEqual(reopened.plan?.shots.map(\.id), ["a", added!, "b"])
        XCTAssertEqual(reopened.session?.state, "ready")
        reopened.moveShots(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(reopened.plan?.shots.first?.id, "b")
        reopened.deleteShot("b")
        XCTAssertNil(reopened.session?.decisions["b"])
        XCTAssertEqual(reopened.takes(for: "a").count, 1)
        XCTAssertEqual(reopened.listPlans().first?.id, "demo-plan")
    }

    func testStartingTheSamePlanAgainKeepsTakes() throws {
        let store = CaptureTourStore(root: root, defaults: defaults)
        let a = CaptureShot(id: "a", title: "A")
        try store.start(plan([a]))
        let m = TakeMeasurement(durationS: 3, transcript: "", segments: [], loudnessDB: [], speechAvailable: false)
        store.addTake(shot: a, number: 1, files: ["takes/a/take-1.mov"], measurement: m, evaluation: TakeEvaluator.evaluate(m, shot: a, language: "zh"))
        try store.start(plan([a, CaptureShot(id: "b", title: "B")]))
        XCTAssertEqual(store.takes(for: "a").count, 1)
        XCTAssertEqual(store.plan?.shots.count, 2)
        XCTAssertThrowsError(try store.replacePlan(CaptureTourManifest(tourID: "other", title: "X", shots: [a])))
    }
}
