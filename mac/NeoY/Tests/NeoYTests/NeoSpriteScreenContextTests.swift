import AppKit
import XCTest
@testable import NeoY

@available(macOS 14.0, *)
final class NeoSpriteScreenContextTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let sprite = CGSize(width: 176, height: 196)

    func testNineRegionsStayInsideVisibleDesktop() {
        let context = NeoSpriteScreenContext.regions(visible: screen)
        XCTAssertEqual(context.targets.count, 9)
        XCTAssertEqual(context.choices.count, 10) // wander plus nine regions
        for target in context.targets {
            let p = context.destination(for: target.id, from: CGPoint(x: 400, y: 300),
                                        sprite: sprite, currentPID: nil)
            let point = try? XCTUnwrap(p)
            XCTAssertNotNil(point)
            if let point { XCTAssertTrue(screen.insetBy(dx: 12, dy: 12).contains(CGRect(origin: point, size: sprite))) }
        }
    }

    func testTargetControlPositionsSpriteBesideNotOverTheElement() throws {
        let rect = CGRect(x: 810, y: 420, width: 110, height: 35)
        let screenTarget = NeoSpriteScreenContext.Target(
            id: "c0", kind: .control, category: "web-button", region: "middle-right", bounds: rect)
        let context = NeoSpriteScreenContext(targets: [screenTarget], visible: screen,
                                             appPID: 1234, createdAt: Date(), chromeTabToken: 77)
        let p = try XCTUnwrap(context.destination(for: "c0", from: CGPoint(x: 900, y: 350),
                                                  sprite: sprite, currentPID: 1234))
        let window = CGRect(origin: p, size: sprite)
        XCTAssertFalse(window.intersects(rect.insetBy(dx: -12, dy: -12)), "Sitting next to a button must not cover the button")
        XCTAssertTrue(screen.insetBy(dx: 12, dy: 12).contains(window))
        XCTAssertNil(context.destination(for: "c0", from: .zero, sprite: sprite, currentPID: 9999))
        XCTAssertTrue(context.choices["c0"]?.contains("Active Chrome tab") == true)
        XCTAssertFalse(context.choices.values.joined().contains("http"))
    }

    func testExpiredOrHiddenControlHasNoDestination() {
        let target = NeoSpriteScreenContext.Target(id: "e0", kind: .control,
            category: "button", region: "middle-left", bounds: CGRect(x: 100, y: 100, width: 70, height: 30))
        let old = NeoSpriteScreenContext(targets: [target], visible: screen, appPID: 1234,
                                         createdAt: Date().addingTimeInterval(-30), chromeTabToken: nil)
        XCTAssertNil(old.destination(for: "e0", from: .zero, sprite: sprite, currentPID: 1234))
        let nearEdge = NeoSpriteScreenContext(targets: [NeoSpriteScreenContext.Target(
            id: "e1", kind: .control, category: "button", region: "lower-left",
            bounds: CGRect(x: 0, y: 0, width: 1440, height: 900))], visible: screen,
            appPID: 1234, createdAt: Date(), chromeTabToken: nil)
        XCTAssertNil(nearEdge.destination(for: "e1", from: .zero, sprite: sprite, currentPID: 1234),
                     "No available free space means no target, rather than covering the UI")
    }

    func testAccessibilityCategoryPrivacyAndChromePIDClassifier() {
        XCTAssertEqual(NeoSpriteScreenContext.roleCategory("AXButton"), "button")
        XCTAssertEqual(NeoSpriteScreenContext.roleCategory("AXTextField"), "input")
        XCTAssertEqual(NeoSpriteScreenContext.roleCategory("AXImage"), "image")
        XCTAssertNil(NeoSpriteScreenContext.roleCategory("AXStaticText"))
        XCTAssertNil(NeoSpriteScreenContext.roleCategory("AXSecureTextField"))
        XCTAssertNil(NeoSpriteScreenContext.roleCategory("AXWebArea"))
        XCTAssertTrue(NeoSpriteScreenContext.isChrome("com.google.Chrome"))
        XCTAssertFalse(NeoSpriteScreenContext.isChrome("com.apple.Safari"))
        XCTAssertFalse(NeoSpriteScreenContext.isChrome(nil))
        let ax = CGRect(x: 150, y: 250, width: 110, height: 32)
        let converted = NeoSpriteScreenContext.cocoaRect(ax: ax, primaryTop: 900)
        XCTAssertEqual(converted.origin.y, 618)
    }
}
