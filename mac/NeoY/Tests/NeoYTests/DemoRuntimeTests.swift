import XCTest
@testable import NeoY

final class DemoRuntimeTests: XCTestCase {
    @MainActor
    func testSharedPrimitiveContractAndTimeline() throws {
        XCTAssertEqual(Set(DemoPrimitive.allCases.map(\.rawValue)), Set([
            "step", "spotlight", "annotate", "caption", "say", "cursor", "operation", "highlight",
            "clear", "pause", "resume", "wait", "start_recording", "stop_recording",
        ]))

        let fixedNow = Date(timeIntervalSince1970: 100)
        let timeline = DemoTimeline(clock: { fixedNow })
        timeline.start()
        let rect = DemoTarget(rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        for primitive in [DemoPrimitive.step, .spotlight, .annotate, .caption, .say, .cursor, .highlight, .clear] {
            _ = try timeline.record(primitive, target: rect, text: primitive.rawValue, durationMS: 10)
        }
        _ = try timeline.record(.pause, status: "paused")
        XCTAssertTrue(timeline.isPaused)
        _ = try timeline.record(.resume, status: "resumed")
        XCTAssertFalse(timeline.isPaused)
        _ = try timeline.record(.wait, durationMS: 20)
        let events = timeline.finish(outputReference: "/files/demo.mov")
        XCTAssertEqual(events.first?.primitive, .startRecording)
        XCTAssertEqual(events.last?.primitive, .stopRecording)
        XCTAssertEqual(events.map(\.sequence), Array(0..<events.count))
        let overlay = events.first { $0.primitive == .spotlight }
        XCTAssertEqual(overlay?.frame, DemoFrame(CGRect(x: 1, y: 2, width: 3, height: 4)))
        let persisted = try JSONEncoder().encode(events)
        XCTAssertTrue(String(decoding: persisted, as: UTF8.self).contains(String(UnicodeScalar(34)!) + "frame" + String(UnicodeScalar(34)!)))
        XCTAssertEqual(try JSONDecoder().decode([DemoEvent].self, from: persisted), events)

    }

    func testDemoCheckUnlockFailsClosedOnLockedOrUnavailableDisplay() {
        let unlocked = ["kCGSSessionOnConsoleKey": NSNumber(value: true),
                        "kCGSessionLoginDoneKey": NSNumber(value: true)]
        let ready = DemoScreenStatus.snapshot(session: unlocked, activeDisplays: 1, cgResult: .success)
        XCTAssertEqual(ready["ready"] as? Bool, true)
        XCTAssertEqual(ready["unlocked"] as? Bool, true)

        let locked = ["CGSSessionScreenIsLocked": NSNumber(value: true),
                      "kCGSSessionOnConsoleKey": NSNumber(value: true),
                      "kCGSessionLoginDoneKey": NSNumber(value: true)]
        XCTAssertEqual(DemoScreenStatus.snapshot(session: locked, activeDisplays: 1,
                                                  cgResult: .success)["ready"] as? Bool, false)
        XCTAssertEqual(DemoScreenStatus.snapshot(session: unlocked, activeDisplays: 0,
                                                  cgResult: .success)["ready"] as? Bool, false)
        XCTAssertEqual(DemoScreenStatus.snapshot(session: nil, activeDisplays: 1,
                                                  cgResult: .success)["ready"] as? Bool, false)
        // Fail closed when the login is incomplete, console belongs to a
        // different user or CGSession is unavailable.
        XCTAssertEqual(DemoScreenStatus.snapshot(session: ["kCGSSessionOnConsoleKey": NSNumber(value: true)],
                                                  activeDisplays: 1, cgResult: .success)["ready"] as? Bool, false)
        XCTAssertEqual(DemoScreenStatus.snapshot(session: ["CGSSessionScreenIsLocked": NSNumber(value: false)],
                                                  activeDisplays: 1, cgResult: .success)["ready"] as? Bool, false)
    }

    @MainActor
    func testCursorEventPreservesTargetForPostproductionWithoutMovingThePointer() throws {
        let timeline = DemoTimeline(clock: { Date(timeIntervalSince1970: 180) })
        timeline.start()
        let target = DemoTarget(rect: CGRect(x: 120, y: 80, width: 50, height: 30))
        let event = try timeline.record(.cursor, target: target, durationMS: 1_200)
        XCTAssertEqual(event.frame, DemoFrame(CGRect(x: 120, y: 80, width: 50, height: 30)))
        XCTAssertEqual(event.durationMS, 1_200)
        XCTAssertEqual(event.target, "rect(120,80,50,30)")
    }

    @MainActor
    func testNativeObservedOperationCapturesTimeNotKeystrokeContent() throws {
        let timeline = DemoTimeline(clock: { Date(timeIntervalSince1970: 1000) })
        timeline.start()
        let click = try timeline.recordObservedInput(kind: "click", at: Date(timeIntervalSince1970: 1000.12))
        let typed = try timeline.recordObservedInput(kind: "type", at: Date(timeIntervalSince1970: 1000.22))
        XCTAssertEqual(click.primitive, .operation)
        XCTAssertEqual(click.operation, "click")
        XCTAssertEqual(click.elapsedMS, 120)
        XCTAssertEqual(click.atUnixMS, 1_000_120)
        XCTAssertEqual(click.timingBasis, "native_input_observed")
        XCTAssertNil(click.text)
        XCTAssertEqual(typed.operation, "type")
        XCTAssertEqual(typed.elapsedMS, 220)
        XCTAssertNil(typed.text)
        XCTAssertThrowsError(try timeline.recordObservedInput(kind: "fake", at: Date()))
    }

    func testExplicitRectangleTargetRoundTrips() throws {
        let original = DemoTarget(rect: CGRect(x: 10, y: 20, width: 30, height: 40))
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(DemoTarget.self, from: data), original)
        XCTAssertEqual(original.summary, "rect(10,20,30,40)")
    }
    func testElementIndexTargetRoundTrips() throws {
        let target = DemoTarget(stateID: "state-1", elementIndex: "42", label: "Save", role: "AXButton")
        let data = try JSONEncoder().encode(target)
        let decoded = try JSONDecoder().decode(DemoTarget.self, from: data)
        XCTAssertEqual(decoded.stateID, "state-1")
        XCTAssertEqual(decoded.elementIndex, "42")
        XCTAssertEqual(decoded.summary, "state:state-1/element:42")
    }

    func testInvalidComputerTargetsAreRejected() throws {
        let invalidTargets = [
            "{}",
            "{\"role\":\"AXButton\"}",
            "{\"element_index\":\"42\"}",
            "{\"state_id\":\"s1\",\"element_index\":42}",
            "{\"rect\":\"invalid\"}",
        ]
        for value in invalidTargets {
            XCTAssertThrowsError(try JSONDecoder().decode(DemoTarget.self, from: Data(value.utf8)), value)
        }
        let valid = "{\"state_id\":\"s1\",\"element_index\":\"42\"}"
        XCTAssertNoThrow(try JSONDecoder().decode(DemoTarget.self, from: Data(valid.utf8)))
    }


    func testInnermostKeepsTheInnerCopyOfARepeatedTitle() {
        let outer = CGRect(x: 0, y: 0, width: 100, height: 30)
        let inner = CGRect(x: 10, y: 5, width: 60, height: 20)
        let other = CGRect(x: 200, y: 0, width: 80, height: 30)
        let kept = NeoYAccessibilityController.innermost([
            (" group WebHelm - Collapsed", outer),
            (" group WebHelm - Collapsed", inner),
            ("Google", other),
            ("Google", other),
        ])
        XCTAssertEqual(kept, [1, 2])
    }

    func testPageTargetDecodes() throws {
        let target = try JSONDecoder().decode(DemoTarget.self, from: Data(#"{"label":"Search","role":"AXTextArea","page":true}"#.utf8))
        XCTAssertEqual(target.page, true)
        XCTAssertEqual(target.label, "Search")
    }

    func testControlLookupPrefersExactTitleAndRejectsAmbiguity() throws {
        let tabs: [(title: String, role: String?)] = [("Issues", "AXRadioButton"), ("Issues - help", "AXRadioButton"), ("Issues", "AXButton")]
        XCTAssertEqual(try NeoYAccessibilityController.uniqueMatch(tabs, label: " issues ", role: "AXRadioButton"), 0)
        XCTAssertEqual(try NeoYAccessibilityController.uniqueMatch(tabs, label: "help", role: nil), 1)
        XCTAssertThrowsError(try NeoYAccessibilityController.uniqueMatch(tabs, label: "Issues", role: nil))
        XCTAssertThrowsError(try NeoYAccessibilityController.uniqueMatch(tabs, label: "missing", role: nil))
        XCTAssertThrowsError(try NeoYAccessibilityController.uniqueMatch(tabs, label: "  ", role: nil))
    }
}
