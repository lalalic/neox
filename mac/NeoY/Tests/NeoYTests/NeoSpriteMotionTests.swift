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
        var lowY = point.y, highY = point.y
        var lowX = point.x, highX = point.x
        for _ in 0..<2000 {
            let next = planner.advance(position: point, size: size, visible: visible,
                                       cursor: cursor, seconds: 0.06, pose: .walk)
            traveled += hypot(next.x - point.x, next.y - point.y)
            lowX = min(lowX, next.x)
            highX = max(highX, next.x)
            lowY = min(lowY, next.y)
            highY = max(highY, next.y)
            XCTAssertGreaterThanOrEqual(next.x, 12)
            XCTAssertLessThanOrEqual(next.x + size.width, visible.maxX)
            XCTAssertGreaterThanOrEqual(next.y, visible.minY)
            XCTAssertLessThanOrEqual(next.y + size.height, visible.maxY)
            point = next
        }
        XCTAssertGreaterThan(traveled, 3000)
        XCTAssertGreaterThan(highY - lowY, 230, "Roaming must visit upper and lower regions")
        XCTAssertGreaterThan(highX - lowX, 500, "Roaming must visit both sides of the screen")
    }

    func testSpeakingAndListeningNeverMovePanel() {
        var planner = NeoSpriteMotion()
        let rect = NSRect(x: 0, y: 0, width: 1200, height: 700)
        let position = NSPoint(x: 400, y: 60)
        for pose: NeoSpritePose in [.speaking, .listening, .idle, .hover, .wave, .twirl, .jump, .working] {
            XCTAssertEqual(planner.advance(position: position, size: NSSize(width: 176, height: 196),
                                           visible: rect, cursor: .zero, seconds: 1, pose: pose), position)
        }
    }

    func testRoamingSupportsVerticalAndDiagonalMotionFromManuallyPlacedHeight() {
        var planner = NeoSpriteMotion()
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 176, height: 196)
        let start = NSPoint(x: 1100, y: 540)
        let next = planner.advance(position: start, size: size, visible: screen,
                                   cursor: .zero, seconds: 0.10, pose: .glide)
        XCTAssertNotEqual(next.x, start.x)
        XCTAssertNotEqual(next.y, start.y)
        XCTAssertLessThan(hypot(next.x - start.x, next.y - start.y), 11.6)
    }

    func testOrbitIsTwoDimensionalSmoothAndWithinScreen() {
        var planner = NeoSpriteMotion()
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 720)
        let size = NSSize(width: 176, height: 196)
        var p = NSPoint(x: 550, y: 330)
        let original = p
        var xs = [p.x], ys = [p.y]
        for _ in 0..<300 {
            let next = planner.advance(position: p, size: size, visible: screen,
                                       cursor: .zero, seconds: 0.06, pose: .orbit)
            XCTAssertLessThanOrEqual(hypot(next.x - p.x, next.y - p.y), 5.8)
            XCTAssertGreaterThanOrEqual(next.x, 12)
            XCTAssertGreaterThanOrEqual(next.y, 12)
            XCTAssertLessThanOrEqual(next.x + size.width, screen.maxX - 12)
            XCTAssertLessThanOrEqual(next.y + size.height, screen.maxY - 12)
            xs.append(next.x)
            ys.append(next.y)
            p = next
        }
        XCTAssertGreaterThan((xs.max() ?? 0) - (xs.min() ?? 0), 70)
        XCTAssertGreaterThan((ys.max() ?? 0) - (ys.min() ?? 0), 70)
        XCTAssertLessThan(hypot(p.x - original.x, p.y - original.y), 150)
    }

    func testCursorAvoidanceAndDragRouteReset() {
        var planner = NeoSpriteMotion()
        let screen = NSRect(x: 0, y: 0, width: 1200, height: 780)
        let size = NSSize(width: 176, height: 196)
        let start = NSPoint(x: 760, y: 350)
        // Never drift beneath the pointer while the user is trying to click Neo.
        let pointer = NSPoint(x: start.x + 88, y: start.y + 98)
        let still = planner.advance(position: start, size: size, visible: screen,
                                    cursor: pointer, seconds: 0.08, pose: .walk)
        XCTAssertEqual(still, start)
        planner.resetRoute()
        let moved = planner.advance(position: start, size: size, visible: screen,
                                    cursor: .zero, seconds: 0.08, pose: .glide)
        XCTAssertNotEqual(moved, start)
    }

    func testMoveTowardSemanticTargetAndFreezeForSpeaking() {
        var motion = NeoSpriteMotion()
        let visible = NSRect(x: 0, y: 0, width: 1400, height: 900)
        let size = NSSize(width: 176, height: 196)
        let target = NSPoint(x: 520, y: 580)
        let start = NSPoint(x: 80, y: 70)
        let first = motion.advance(position: start, size: size, visible: visible,
                                   cursor: .zero, seconds: 0.10, pose: .glide, destination: target)
        XCTAssertGreaterThan(first.x, start.x)
        XCTAssertGreaterThan(first.y, start.y)
        let duringSpeech = motion.advance(position: first, size: size, visible: visible,
                                          cursor: .zero, seconds: 0.10, pose: .speaking, destination: target)
        XCTAssertEqual(duringSpeech, first)
        var pos = first
        for _ in 0..<1200 {
            pos = motion.advance(position: pos, size: size, visible: visible,
                                 cursor: .zero, seconds: 0.10, pose: .glide, destination: target)
        }
        XCTAssertEqual(pos.x, target.x, accuracy: 2)
        XCTAssertEqual(pos.y, target.y, accuracy: 2)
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
        XCTAssertGreaterThan(hypot(r.x - start.x, r.y - start.y),
                             hypot(w.x - start.x, w.y - start.y))
        XCTAssertLessThan(hypot(r.x - start.x, r.y - start.y), 18)
    }
}
