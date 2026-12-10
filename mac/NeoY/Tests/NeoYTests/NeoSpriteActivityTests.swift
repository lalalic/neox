import XCTest
@testable import NeoY

final class NeoSpriteActivityTests: XCTestCase {
    func testIdleWorkingCompletionAndReset() {
        var activity = NeoSpriteActivity()
        XCTAssertEqual(activity.snapshot.mood, .idle)
        let id = UUID()
        activity.record(callID: id, name: "shell", status: .started)
        XCTAssertEqual(activity.snapshot, NeoSpriteSnapshot(mood: .working, activeCount: 1,
                                                             message: "Neo is working…"))
        activity.record(callID: id, name: "shell", status: .succeeded)
        XCTAssertEqual(activity.snapshot.mood, .completed)
        activity.clearTerminal()
        XCTAssertEqual(activity.snapshot.mood, .idle)
    }

    func testConcurrenceAndFailedCalls() {
        var activity = NeoSpriteActivity()
        let id1 = UUID(), id2 = UUID()
        activity.record(callID: id1, name: "shell", status: .started)
        activity.record(callID: id2, name: "heal.agent", status: .started)
        XCTAssertEqual(activity.snapshot.mood, .healing)
        XCTAssertEqual(activity.snapshot.activeCount, 2)
        activity.record(callID: id1, name: "shell", status: .failed)
        XCTAssertEqual(activity.snapshot.mood, .healing)
        activity.record(callID: UUID(), name: "unknown", status: .succeeded)
        XCTAssertEqual(activity.snapshot.activeCount, 1)
        activity.record(callID: id2, name: "heal.agent", status: .succeeded)
        XCTAssertEqual(activity.snapshot.mood, .attention)
    }

    func testDeniedWarningAndCaptureState() {
        var activity = NeoSpriteActivity()
        activity.setCapturing(true)
        XCTAssertEqual(activity.snapshot.mood, .working)
        activity.setCapturing(false, finished: true)
        XCTAssertEqual(activity.snapshot.mood, .completed)
        let id = UUID()
        activity.record(callID: id, name: "shell", status: .started)
        activity.record(callID: id, name: "shell", status: .denied)
        XCTAssertEqual(activity.snapshot.mood, .attention)
    }
}
