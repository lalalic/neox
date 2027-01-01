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

    func testPlanFileOpensWhereItIsAndOwnsItsTakes() throws {
        // A <name>.rp.json in a Neo project is opened in place: progress and
        // takes go beside it under its own name, and its type is kept.
        let folder = root.appendingPathComponent("project/.market/recording", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("demo.rp.json")
        let a = CaptureShot(id: "a", title: "A", kind: "screen"), b = CaptureShot(id: "b", title: "B", kind: "voice")
        var manifest = plan([a, b]); manifest.type = "record-plan"
        try JSONEncoder().encode(manifest).write(to: file)
        let before = try Data(contentsOf: file)

        let store = CaptureTourStore(root: root.appendingPathComponent("neo"), defaults: defaults)
        try store.openFile(file)
        XCTAssertEqual(try Data(contentsOf: file), before, "opening does not rewrite the file")
        XCTAssertEqual(store.planURL("demo-plan").standardizedFileURL.path, file.standardizedFileURL.path)
        XCTAssertEqual(store.directory("demo-plan").standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertEqual(store.session?.currentShotID, "a")
        let take = try store.nextTakeFiles(for: a)
        XCTAssertEqual(take.relative, ["demo.takes/a/take-1.mov"])
        store.skip(shotID: "b")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("demo.progress.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("progress.json").path))

        // An edit saves the same file and keeps its type.
        store.updateShot(CaptureShot(id: "a", title: "A2", kind: "screen"))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        XCTAssertEqual(saved?["type"] as? String, "record-plan")
        XCTAssertEqual(((saved?["shots"] as? [[String: Any]])?.first)?["title"] as? String, "A2")

        // A new store finds it again; other kinds of file are refused.
        let reopened = CaptureTourStore(root: root.appendingPathComponent("neo"), defaults: defaults)
        XCTAssertEqual(reopened.session?.decisions["b"]?.status, "skipped")
        XCTAssertEqual(reopened.listPlans().map(\.id), ["demo-plan"])
        manifest.type = "markcut"
        let wrong = folder.appendingPathComponent("wrong.rp.json")
        try JSONEncoder().encode(manifest).write(to: wrong)
        XCTAssertThrowsError(try reopened.openFile(wrong))
        XCTAssertThrowsError(try reopened.openFile(folder.appendingPathComponent("plan.json")))
    }

    func testPlanInLibraryFolderWithExistingFootage() throws {
        // A plan.json in a product library keeps its folder; existing
        // footage resolves relative to it and can stand in for a take.
        let library = root.appendingPathComponent("library/.market", isDirectory: true)
        let folder = library.appendingPathComponent("recording", isDirectory: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("capture"), withIntermediateDirectories: true)
        try Data("v".utf8).write(to: library.appendingPathComponent("capture/a.mp4"))
        let auto = ExistingCapture(captureID: "a", status: "VERIFIED", video: "../capture/a.mp4", markcut: "../capture/a.md")
        let a = CaptureShot(id: "a", title: "A", kind: "screen", existing: [auto])
        let b = CaptureShot(id: "b", title: "B", kind: "screen")
        let store = CaptureTourStore(root: root.appendingPathComponent("neo"), defaults: defaults)
        try store.start(plan([a, b]), folder: folder)
        XCTAssertEqual(store.directory("demo-plan").standardizedFileURL.path, folder.standardizedFileURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("plan.json").path))
        XCTAssertEqual(store.existingURL(auto.video)?.path, library.appendingPathComponent("capture/a.mp4").standardizedFileURL.path)
        XCTAssertTrue(try store.nextTakeFiles(for: b).main.path.hasPrefix(folder.standardizedFileURL.path))

        store.useExisting(shotID: "a", capture: "a", advance: true)
        XCTAssertEqual(store.status(of: "a"), "existing")
        XCTAssertEqual(store.session?.currentShotID, "b")
        let status = try JSONSerialization.jsonObject(with: Data(store.statusJSON().utf8)) as? [String: Any]
        XCTAssertEqual(status?["using_existing"] as? Int, 1)
        XCTAssertEqual(status?["remaining"] as? Int, 1)
        let first = (status?["shots"] as? [[String: Any]])?.first
        XCTAssertEqual(first?["uses_existing"] as? Bool, true)
        XCTAssertNotNil(((first?["existing"] as? [[String: Any]])?.first)?["video"] as? String)

        // A new store finds the linked plan again.
        let reopened = CaptureTourStore(root: root.appendingPathComponent("neo"), defaults: defaults)
        XCTAssertEqual(reopened.plan?.shots.first?.existing?.first?.captureID, "a")
        XCTAssertEqual(reopened.listPlans().map(\.id), ["demo-plan"])
        XCTAssertEqual(reopened.status(of: "a"), "existing")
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
