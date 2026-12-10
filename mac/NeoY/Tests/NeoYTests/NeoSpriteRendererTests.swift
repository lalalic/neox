import AppKit
import SceneKit
import XCTest
@testable import NeoY

final class NeoSpriteRendererTests: XCTestCase {
    @MainActor
    func testRendererContainsRealLocal3DGeometryAndTransparentBackground() {
        let renderer = NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: 176, height: 176))
        let scene = renderer.scene
        XCTAssertNotNil(scene)
        XCTAssertGreaterThan(scene?.rootNode.childNodes(passingTest: { node, _ in
            node.geometry != nil
        }).count ?? 0, 12)
        XCTAssertFalse(renderer.allowsCameraControl)
        XCTAssertFalse(renderer.rendersContinuously)
        XCTAssertEqual(renderer.backgroundColor, .clear)
        renderer.apply(.healing)
        renderer.apply(.attention)
        renderer.apply(.completed)
        renderer.isPlaying = false
    }

    @MainActor
    func testOverlayNeverBecomesKeyAndCanBeToggledWithoutNewServices() {
        let defaults = UserDefaults.standard
        let original = defaults.object(forKey: NeoSpriteController.enabledKey)
        defer {
            if let original { defaults.set(original, forKey: NeoSpriteController.enabledKey) }
            else { defaults.removeObject(forKey: NeoSpriteController.enabledKey) }
        }
        defaults.set(false, forKey: NeoSpriteController.enabledKey)
        let existingWindowIDs = Set(NSApp.windows.map { ObjectIdentifier($0) })
        let controller = NeoSpriteController(onOpenSetup: {})
        controller.start()
        controller.setEnabled(true)
        let sprite = NSApp.windows.first {
            $0.identifier?.rawValue == "NeoSpritePanel" && !existingWindowIDs.contains(ObjectIdentifier($0))
        }
        XCTAssertNotNil(sprite)
        XCTAssertFalse(sprite?.canBecomeKey ?? true)
        XCTAssertFalse(sprite?.canBecomeMain ?? true)
        XCTAssertEqual(sprite?.isOpaque, false)
        controller.setEnabled(false)
        XCTAssertFalse(sprite?.isVisible ?? true)
        controller.stop()
    }
}
