import RecordingPlanKit
import XCTest
@testable import NeoY

@MainActor
final class RecordingPlanSiteTests: XCTestCase {
    private let origin = NeoPersonalBrowser.origin

    func testRoutes() {
        XCTAssertEqual(RecordingPlanSite.route("/recording-plan/"), .page)
        XCTAssertEqual(RecordingPlanSite.route("/recording-plan"), .page)
        XCTAssertEqual(RecordingPlanSite.route("/recording-plan/app.mjs"), .page)
        XCTAssertEqual(RecordingPlanSite.route("/recording-plan/api/status"), .status)
        XCTAssertEqual(RecordingPlanSite.route("/recording-plan/api/command"), .command)
        XCTAssertEqual(RecordingPlanSite.route("/recording-plan/media/e/a/0/video"), .media("e/a/0/video"))
        XCTAssertNil(RecordingPlanSite.route("/recording-plan/other.js"))
        XCTAssertTrue(RecordingPlanSite.owns("/recording-plan/x"))
        XCTAssertFalse(RecordingPlanSite.owns("/sprite-studio/"))
    }

    func testAPIRequiresSameOriginIntentAndSignIn() {
        let good = ["sec-fetch-site": "same-origin", "x-neo-recording-plan": "v1", "origin": origin,
                    "content-type": "application/json"]
        let body = Data("{\"command\":\"select\"}".utf8)
        XCTAssertNil(RecordingPlanSite.rejection(.status, method: "GET", headers: good, body: nil) { true })
        XCTAssertNil(RecordingPlanSite.rejection(.command, method: "POST", headers: good, body: body) { true })
        XCTAssertEqual(RecordingPlanSite.rejection(.command, method: "POST", headers: good, body: body) { false }?.status, 401)
        var cross = good; cross["sec-fetch-site"] = "cross-site"
        XCTAssertEqual(RecordingPlanSite.rejection(.command, method: "POST", headers: cross, body: body) { true }?.status, 403)
        var noIntent = good; noIntent["x-neo-recording-plan"] = nil
        XCTAssertEqual(RecordingPlanSite.rejection(.status, method: "GET", headers: noIntent, body: nil) { true }?.status, 403)
        var otherOrigin = good; otherOrigin["origin"] = "https://evil.example"
        XCTAssertEqual(RecordingPlanSite.rejection(.command, method: "POST", headers: otherOrigin, body: body) { true }?.status, 403)
        XCTAssertEqual(RecordingPlanSite.rejection(.command, method: "GET", headers: good, body: nil) { true }?.status, 405)
        let media = ["sec-fetch-site": "same-origin", "sec-fetch-dest": "video"]
        XCTAssertNil(RecordingPlanSite.rejection(.media("e/a/0/video"), method: "GET", headers: media, body: nil) { true })
        XCTAssertEqual(RecordingPlanSite.rejection(.media("e/a/0/video"), method: "GET", headers: ["sec-fetch-dest": "video"], body: nil) { true }?.status, 403)
    }

    func testMediaOnlyResolvesFilesThePlanReferences() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rp-site-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("lib", isDirectory: true)
        try FileManager.default.createDirectory(at: library.appendingPathComponent("capture"), withIntermediateDirectories: true)
        try Data("v".utf8).write(to: library.appendingPathComponent("capture/a.mp4"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "rp-site-\(UUID().uuidString)"))
        let store = CaptureTourStore(root: root.appendingPathComponent("neo"), defaults: defaults)
        let shot = CaptureShot(id: "a", title: "A", kind: "screen", existing: [ExistingCapture(captureID: "a", video: "../capture/a.mp4")])
        try store.start(CaptureTourManifest(tourID: "p", title: "P", shots: [shot]), folder: library.appendingPathComponent("recording"))
        XCTAssertEqual(RecordingPlanSite.mediaURL("e/a/0/video", store: store)?.path, library.appendingPathComponent("capture/a.mp4").standardizedFileURL.path)
        XCTAssertNil(RecordingPlanSite.mediaURL("e/a/0/preview", store: store))
        XCTAssertNil(RecordingPlanSite.mediaURL("e/a/1/video", store: store))
        XCTAssertNil(RecordingPlanSite.mediaURL("t/a/1/0", store: store))
        XCTAssertNil(RecordingPlanSite.mediaURL("e/../0/video", store: store))
        XCTAssertNil(RecordingPlanSite.mediaURL("x/a/0/video", store: store))
    }
}
