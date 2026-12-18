import AppKit
import SceneKit
import XCTest
@testable import NeoY

final class NeoSpriteChibiTests: XCTestCase {
    @MainActor
    func testPrototypeIsReal3DAndDefaultStillUsesRobot() throws {
        let frame = NSRect(x: 0, y: 0, width: 176, height: 176)
        let robot = NeoSpriteRenderer(frame: frame)
        let chibi = NeoSpriteRenderer(frame: frame, appearance: .chibiPrototype, reduceMotion: true)
        defer { robot.isPlaying = false; chibi.isPlaying = false }

        let oldHead = try node("NeoSpriteHead", in: robot)
        let newHead = try node("NeoSpriteHead", in: chibi)
        XCTAssertNotNil(oldHead.childNode(withName: "NeoSpriteMouth", recursively: false))
        XCTAssertNil(chibi.scene?.rootNode.childNode(withName: "NeoSpriteMouth", recursively: true))
        XCTAssertNil(robot.scene?.rootNode.childNode(withName: "ChibiFace", recursively: true))
        XCTAssertEqual(chibi.backgroundColor, .clear)
        XCTAssertFalse(chibi.allowsCameraControl)
        XCTAssertGreaterThan(newHead.childNodes(passingTest: { n, _ in n.geometry != nil }).count, 30)

        let nose = try node("ChibiNose", in: chibi)
        let hairBack = try node("ChibiHairBack", in: chibi)
        XCTAssertGreaterThan(nose.position.z - hairBack.position.z, 0.60)
        XCTAssertTrue(nose.geometry is SCNSphere)
        XCTAssertTrue(hairBack.geometry is SCNSphere)
        for name in ["ChibiTorso", "ChibiHandL", "ChibiHandR", "ChibiShoeL", "ChibiShoeR"] {
            XCTAssertNotNil(try node(name, in: chibi).geometry)
        }
        let front = nose.convertPosition(SCNVector3Zero, to: nil)
        newHead.eulerAngles.y = .pi / 2
        let side = nose.convertPosition(SCNVector3Zero, to: nil)
        XCTAssertGreaterThan(abs(side.x - front.x), 0.42)
        XCTAssertGreaterThan(abs(side.z - front.z), 0.42)
    }

    @MainActor
    func testFaceCuesAreDistinctAndIndependentOfMotion() throws {
        let frame = NSRect(x: 0, y: 0, width: 176, height: 176)
        let renderer = NeoSpriteRenderer(frame: frame, appearance: .chibiPrototype, reduceMotion: false)
        defer { renderer.isPlaying = false }
        let mouth = try node("ChibiMouth", in: renderer)
        let leftEye = try node("ChibiEyeL", in: renderer)
        let rightEye = try node("ChibiEyeR", in: renderer)
        XCTAssertNotNil(leftEye.action(forKey: "chibiBlink"))
        let distinct = Set(NeoSpriteChibiRig.MouthShape.allCases.map { shape -> String in
            renderer.setChibiMouthShape(shape)
            return "\(mouth.scale.x):\(mouth.scale.y)"
        })
        XCTAssertEqual(distinct.count, NeoSpriteChibiRig.MouthShape.allCases.count)

        renderer.setChibiMouthShape(.open)
        renderer.setChibiBlink(true)
        XCTAssertEqual(leftEye.scale.y, 0.08, accuracy: 0.0001)
        XCTAssertEqual(rightEye.scale.y, 0.08, accuracy: 0.0001)
        XCTAssertEqual(leftEye.scale.x, 1, accuracy: 0.0001)
        renderer.setChibiBlink(false)
        XCTAssertEqual(leftEye.scale.y, 1, accuracy: 0.0001)

        let character = try node("NeoSpriteCharacter", in: renderer)
        let arm = try node("ChibiShoulderL", in: renderer)
        let leg = try node("ChibiHipR", in: renderer)
        renderer.setPose(.walk)
        XCTAssertNotNil(arm.action(forKey: "gait"))
        XCTAssertNotNil(leg.action(forKey: "gait"))
        renderer.setPose(.run)
        XCTAssertNotNil(leg.action(forKey: "gait"))
        renderer.setPose(.jump)
        XCTAssertNotNil(character.action(forKey: "celebrate"))
        XCTAssertNil(leg.action(forKey: "gait"))
        renderer.setPose(.sit)
        XCTAssertNotNil(character.action(forKey: "sit"))
        XCTAssertNil(character.action(forKey: "celebrate"))
        renderer.setPose(.twirl)
        XCTAssertNotNil(character.action(forKey: "twirl"))
        XCTAssertEqual(mouth.scale.y, 0.94, accuracy: 0.0001)
    }

    @MainActor
    func testReduceMotionAndPoseResetForChibi() throws {
        let renderer = NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: 176, height: 176),
                                         appearance: .chibiPrototype, reduceMotion: true)
        defer { renderer.isPlaying = false }
        let eye = try node("ChibiEyeL", in: renderer)
        let character = try node("NeoSpriteCharacter", in: renderer)
        XCTAssertNil(eye.action(forKey: "chibiBlink"))
        XCTAssertNotNil(eye.childNode(withName: "ChibiIris", recursively: false)?.geometry)
        renderer.setPose(.sit)
        XCTAssertEqual(character.position.y, -0.11, accuracy: 0.0001)
        XCTAssertEqual(character.scale.x, 0.82, accuracy: 0.0001)
        renderer.setPose(.walk)
        XCTAssertEqual(character.position.y, 0.04, accuracy: 0.0001)
        XCTAssertEqual(character.scale.x, 1, accuracy: 0.0001)
        XCTAssertNil(try node("ChibiHipR", in: renderer).action(forKey: "gait"))
    }

    @MainActor
    func testNativePanelReceivesPrototypeWithoutBecomingKey() throws {
        let defaults = UserDefaults.standard
        let enabledKey = NeoSpriteController.enabledKey
        let original = defaults.object(forKey: enabledKey)
        let existingWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })
        defaults.set(false, forKey: enabledKey)
        let controller = NeoSpriteController(voice: VoiceSessionController(), onOpenSetup: {}, onListen: {},
                                             appearance: .chibiPrototype)
        defer {
            controller.stop()
            if let original { defaults.set(original, forKey: enabledKey) }
            else { defaults.removeObject(forKey: enabledKey) }
        }
        controller.start()
        controller.setEnabled(true)
        let panel = try XCTUnwrap(NSApp.windows.first {
            $0.identifier?.rawValue == "NeoSpritePanel" && !existingWindows.contains(ObjectIdentifier($0))
        })
        let spriteView = try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? NeoSpriteRenderer }.first)
        XCTAssertNotNil(try node("ChibiFace", in: spriteView).geometry)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.isVisible)
        controller.setEnabled(false)
        XCTAssertFalse(panel.isVisible)
    }

    @MainActor
    private func node(_ name: String, in renderer: NeoSpriteRenderer) throws -> SCNNode {
        try XCTUnwrap(renderer.scene?.rootNode.childNode(withName: name, recursively: true))
    }
}
