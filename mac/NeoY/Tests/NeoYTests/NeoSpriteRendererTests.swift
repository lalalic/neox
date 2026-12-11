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
        renderer.setPose(.working)
        renderer.setPose(.walk)
        renderer.setPose(.glide)
        renderer.setPose(.orbit)
        renderer.setPose(.hover)
        renderer.setPose(.wave)
        renderer.setPose(.twirl)
        renderer.setPose(.sit)
        renderer.setPose(.peek)
        renderer.setPose(.observe)
        renderer.setPose(.run)
        renderer.setPose(.listening)
        renderer.setPose(.speaking)
        renderer.setPose(.jump)
        renderer.setPose(.recovering)
        renderer.isPlaying = false
    }

    @MainActor
    func testRepeatedStateChangesCannotAccumulatePositionOrRotationDrift() throws {
        let renderer = NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: 176, height: 176))
        let character = try XCTUnwrap(renderer.scene?.rootNode.childNode(withName: "NeoSpriteCharacter", recursively: false))
        let head = try XCTUnwrap(character.childNode(withName: "NeoSpriteHead", recursively: false))
        let expectedY = CGFloat(0.04)
        for i in 0..<500 {
            // Simulate interruption at arbitrary phase of a previously running action.
            character.position.y = CGFloat(i % 3 == 0 ? 50 : -50)
            character.eulerAngles.y = .pi
            character.scale = SCNVector3(0.5, 0.5, 0.5)
            head.eulerAngles.z = 0.5
            renderer.apply([.idle, .working, .healing, .attention, .completed][i % 5])
            XCTAssertEqual(character.position.y, expectedY, accuracy: 0.0001,
                           "A state transition must reset the rest position")
            XCTAssertEqual(head.eulerAngles.z, 0, accuracy: 0.0001)
            XCTAssertEqual(character.eulerAngles.y, 0, accuracy: 0.0001,
                           "Twirl must never leave accumulated yaw after a state change")
            XCTAssertEqual(character.scale.y, 1, accuracy: 0.0001,
                           "Sitting must not leave permanent body shrinkage")
        }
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
        let controller = NeoSpriteController(voice: VoiceSessionController(), onOpenSetup: {}, onListen: {}, onOpenVoice: {})
        controller.start()
        controller.setEnabled(true)
        let sprite = NSApp.windows.first {
            $0.identifier?.rawValue == "NeoSpritePanel" && !existingWindowIDs.contains(ObjectIdentifier($0))
        }
        XCTAssertNotNil(sprite)
        XCTAssertFalse(sprite?.canBecomeKey ?? true)
        XCTAssertFalse(sprite?.canBecomeMain ?? true)
        XCTAssertEqual(sprite?.isOpaque, false)
        XCTAssertFalse(sprite?.contentView?.subviews.contains(where: { $0 is NSTextField }) ?? true,
                       "Sprite must express state through motion and color, not text")
        controller.setEnabled(false)
        XCTAssertFalse(sprite?.isVisible ?? true)
        controller.stop()
    }
}
