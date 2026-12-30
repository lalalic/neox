import RecordingPlanKit
import XCTest
@testable import NeoY

@MainActor
final class RecordingPlanSiteTests: XCTestCase {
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
