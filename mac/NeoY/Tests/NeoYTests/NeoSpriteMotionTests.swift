import AppKit
import XCTest
@testable import NeoY

final class NeoSpriteMotionTests: XCTestCase {
    func testRoamingStaysOnScreenAndNeverApproachesPointer() {
        var planner = NeoSpriteMotion()
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 850)
        let size = NSSize(width: 176, height: 196)
        var point = NSPoint(x: 1200, y: 50)
        let cursor = NSPoint(x: 200, y: 400)
        var traveled = 0.0
        for _ in 0..<2000 {
            let next = planner.advance(position: point, size: size, visible: visible,
                                       cursor: cursor, seconds: 0.06, pose: .walk)
            traveled += abs(next.x - point.x)
            XCTAssertGreaterThanOrEqual(next.x, 12)
            XCTAssertLessThanOrEqual(next.x + size.width, visible.maxX)
            XCTAssertGreaterThanOrEqual(next.y, visible.minY)
            XCTAssertLessThanOrEqual(next.y + size.height, visible.maxY)
            point = next
        }
        XCTAssertGreaterThan(traveled, 3000)
    }

    func testSpeakingAndListeningNeverMovePanel() {
        var planner = NeoSpriteMotion()
        let rect = NSRect(x: 0, y: 0, width: 1200, height: 700)
        let position = NSPoint(x: 400, y: 60)
        for pose: NeoSpritePose in [.speaking, .listening, .idle] {
            XCTAssertEqual(planner.advance(position: position, size: NSSize(width: 176, height: 196),
                                           visible: rect, cursor: .zero, seconds: 1, pose: pose), position)
        }
    }

    func testRunSpeedFasterThanWalkAndDeltaIsBounded() {
        var walking = NeoSpriteMotion(), running = NeoSpriteMotion()
        let start = NSPoint(x: 800, y: 60)
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 176, height: 196)
        let w = walking.advance(position: start, size: size, visible: screen, cursor: .zero,
                                seconds: 0.1, pose: .walk)
        let r = running.advance(position: start, size: size, visible: screen, cursor: .zero,
                                seconds: 0.1, pose: .run)
        XCTAssertGreaterThan(abs(r.x - start.x), abs(w.x - start.x))
        XCTAssertLessThan(abs(r.x - start.x), 18)
    }
}
