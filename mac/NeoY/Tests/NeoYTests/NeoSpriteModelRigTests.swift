import AppKit
import Metal
import SceneKit
import XCTest
@testable import NeoY

@MainActor
final class NeoSpriteModelRigTests: XCTestCase {
    private typealias Box = (lo: SIMD3<Float>, hi: SIMD3<Float>)

    /// A blocky chibi: big head, thin neck, torso, separate arms and legs.
    private let chibi: [Box] = [
        (SIMD3(-0.55, 0.95, -0.45), SIMD3(0.55, 1.95, 0.45)),
        (SIMD3(-0.12, 0.80, -0.10), SIMD3(0.12, 0.95, 0.10)),
        (SIMD3(-0.35, 0.25, -0.25), SIMD3(0.35, 0.80, 0.25)),
        (SIMD3(0.42, 0.20, -0.12), SIMD3(0.60, 0.75, 0.12)),
        (SIMD3(-0.60, 0.20, -0.12), SIMD3(-0.42, 0.75, 0.12)),
        (SIMD3(0.06, -0.35, -0.15), SIMD3(0.30, 0.25, 0.15)),
        (SIMD3(-0.30, -0.35, -0.15), SIMD3(-0.06, 0.25, 0.15)),
    ]

    /// Subdivided boxes with per-face normals, as one indexed part.
    private func model(_ boxes: [Box], steps: Int = 24) -> NeoSpriteModelAsset.Model {
        var positions: [Float] = [], normals: [Float] = [], uvs: [Float] = [], indices: [UInt16] = []
        for box in boxes {
            for axis in 0..<3 {
                for sign: Float in [-1, 1] {
                    let u = (axis + 1) % 3, v = (axis + 2) % 3
                    let base = UInt16(positions.count / 3)
                    for i in 0...steps {
                        for j in 0...steps {
                            var p = SIMD3<Float>()
                            p[axis] = sign < 0 ? box.lo[axis] : box.hi[axis]
                            p[u] = box.lo[u] + (box.hi[u] - box.lo[u]) * Float(i) / Float(steps)
                            p[v] = box.lo[v] + (box.hi[v] - box.lo[v]) * Float(j) / Float(steps)
                            var n = SIMD3<Float>()
                            n[axis] = sign
                            positions += [p.x, p.y, p.z]
                            normals += [n.x, n.y, n.z]
                            uvs += [Float(i) / Float(steps), Float(j) / Float(steps)]
                        }
                    }
                    let row = UInt16(steps + 1)
                    for i in 0..<UInt16(steps) {
                        for j in 0..<UInt16(steps) {
                            let a = base + i * row + j, b = a + row
                            indices += sign > 0 ? [a, b, a + 1, a + 1, b, b + 1] : [a, a + 1, b, a + 1, b + 1, b]
                        }
                    }
                }
            }
        }
        func data<T>(_ values: [T]) -> Data { values.withUnsafeBufferPointer { Data(buffer: $0) } }
        let count = positions.count / 3
        let part = NeoSpriteModelAsset.Part(positions: data(positions), normals: data(normals), uvs: data(uvs),
                                            indices: data(indices), bytesPerIndex: 2, vertexCount: count,
                                            triangleCount: indices.count / 3)
        return NeoSpriteModelAsset.Model(parts: [part], texture: nil, vertices: count, triangles: indices.count / 3)
    }

    func testAnatomyFindsNeckCrotchTorsoAndLimbWeights() throws {
        let part = model(chibi).parts[0]
        let anatomy = NeoSpriteModelRig.analyze(NeoSpriteModelRig.floats3(part.positions, part.vertexCount))
        XCTAssertEqual(anatomy.neckY, 0.875, accuracy: 0.1)
        XCTAssertEqual(anatomy.crotchY, 0.25, accuracy: 0.07)
        XCTAssertEqual(anatomy.torsoHalf, 0.37, accuracy: 0.05)
        XCTAssertEqual(anatomy.legOuter, 0.324, accuracy: 0.03)
        XCTAssertGreaterThan(anatomy.hipX, 0.1)
        XCTAssertLessThan(anatomy.hipX, 0.3)

        func dominant(_ p: SIMD3<Float>) -> UInt16 {
            let (bones, weights) = NeoSpriteModelRig.weigh(p, anatomy)
            let best = (0..<4).max { weights[$0] < weights[$1] }!
            return bones[best]
        }
        typealias Bone = NeoSpriteModelRig.Bone
        XCTAssertEqual(dominant(SIMD3(0, 1.5, 0.45)), Bone.head.rawValue)
        XCTAssertEqual(dominant(SIMD3(0, 0.5, 0.25)), Bone.torso.rawValue)
        XCTAssertEqual(dominant(SIMD3(0.5, 0.5, 0)), Bone.rightArm.rawValue)
        XCTAssertEqual(dominant(SIMD3(-0.5, 0.3, 0)), Bone.leftArm.rawValue)
        XCTAssertEqual(dominant(SIMD3(-0.18, -0.2, 0)), Bone.leftLeg.rawValue)
        XCTAssertEqual(dominant(SIMD3(0.18, -0.3, 0)), Bone.rightLeg.rawValue)
        let (_, weights) = NeoSpriteModelRig.weigh(SIMD3(0.2, 0.25, 0), anatomy)
        XCTAssertEqual(weights.sum(), 1, accuracy: 1e-4)
        XCTAssertGreaterThan(weights[0], 0.05, "seam vertices blend torso and leg")
        XCTAssertGreaterThan(weights[3], 0.05)
    }

    private func pixels(_ view: SCNView) throws -> [UInt8] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = view.scene
        renderer.pointOfView = view.pointOfView
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: 176, height: 196), antialiasingMode: .none)
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                              bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return bytes
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var changed = 0
        for i in stride(from: 0, to: min(a.count, b.count), by: 4) {
            let d = (0..<4).map { abs(Int(a[i + $0]) - Int(b[i + $0])) }.max() ?? 0
            if d > 40 { changed += 1 }
        }
        return Double(changed) / Double(max(a.count / 4, 1))
    }

    private func covered(_ a: [UInt8]) -> Double {
        Double(stride(from: 3, to: a.count, by: 4).filter { a[$0] > 0 }.count) / Double(max(a.count / 4, 1))
    }

    func testSkinnedRestPoseMatchesFittedModelAndPosesMoveLimbsAndHead() throws {
        let frame = NSRect(x: 0, y: 0, width: 176, height: 196)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NeoSpriteRenderer(frame: frame, appearance: .robot, reduceMotion: true)
        window.contentView = view
        defer { window.orderOut(nil) }
        let character = try XCTUnwrap(view.scene?.rootNode.childNode(withName: "NeoSpriteCharacter", recursively: false))
        func joints() -> [[CGFloat]] { ([view.head] + view.arms + view.legs).map { [$0.position.x, $0.position.y, $0.position.z] } }
        let stockJoints = joints()
        let builtIn = try pixels(view)

        let rig = view.prepareBody(model(chibi))
        view.replaceBodyAppearance(with: rig)
        let holder = try XCTUnwrap(character.childNode(withName: "NeoSpriteAppliedModel", recursively: false))
        XCTAssertTrue(holder.childNodes.allSatisfy { $0.skinner != nil })
        XCTAssertEqual(Float(view.head.position.y), rig.anatomy.neckY, accuracy: 1e-5)
        XCTAssertLessThan(Float(view.arms.map(\.position.x).min()!), rig.anatomy.centerX)
        let skinnedRest = try pixels(view)
        XCTAssertGreaterThan(covered(skinnedRest), 0.05)
        XCTAssertGreaterThan(difference(builtIn, skinnedRest), 0.02, "the model replaces the stock Sprite")

        // The same fitted vertices without skinning must render identically:
        // proves the bind pose, including the character's rest offset.
        func reference() -> SCNNode {
            let rigid = SCNNode()
            for node in holder.childNodes {
                let copy = SCNNode(geometry: node.skinner?.baseGeometry ?? node.geometry)
                rigid.addChildNode(copy)
            }
            return rigid
        }
        for offset in [SCNVector3Zero, SCNVector3(0.3, 0.2, 0)] {
            let base = character.position
            character.position = SCNVector3(base.x + offset.x, base.y + offset.y, base.z)
            let skinned = try pixels(view)
            holder.isHidden = true
            let rigid = reference()
            character.addChildNode(rigid)
            let expected = try pixels(view)
            rigid.removeFromParentNode()
            holder.isHidden = false
            character.position = base
            XCTAssertLessThan(difference(skinned, expected), 0.003, "rest pose offset \(offset)")
        }

        // Stock pose angles now visibly move the model's limbs and head.
        let right = try XCTUnwrap(view.arms.first { $0.position.x > 0 })
        right.eulerAngles.z = 1.15
        let wave = try pixels(view)
        XCTAssertGreaterThan(difference(skinnedRest, wave), 0.003)
        right.eulerAngles.z = 0
        for (index, leg) in view.legs.enumerated() { leg.eulerAngles.z = index == 0 ? 0.65 : -0.65 }
        let legsOut = try pixels(view)
        XCTAssertGreaterThan(difference(skinnedRest, legsOut), 0.003)
        for leg in view.legs { leg.eulerAngles.z = 0 }
        view.head.eulerAngles.z = 0.3
        XCTAssertGreaterThan(difference(skinnedRest, try pixels(view)), 0.01)
        view.head.eulerAngles.z = 0

        view.replaceBodyAppearance(with: nil)
        XCTAssertNil(character.childNode(withName: "NeoSpriteAppliedModel", recursively: false))
        XCTAssertNil(character.childNode(withName: "NeoSpriteAppliedTorso", recursively: false))
        XCTAssertEqual(joints(), stockJoints)
        XCTAssertLessThan(difference(builtIn, try pixels(view)), 0.003, "revert restores the stock Sprite exactly")
    }

    /// Owner QA on a real Studio GLB: renders rest, walk, wave, sit, head tilt
    /// with closed eyes, and talking into one PNG for visual review.
    func testRealModelPoseSheetForOwnerQA() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["NEO_SPRITE_RIG_QA_GLB"], let out = env["NEO_SPRITE_RIG_QA_OUT"] else {
            throw XCTSkip("Set NEO_SPRITE_RIG_QA_GLB and NEO_SPRITE_RIG_QA_OUT to render a real model.")
        }
        let glb = try Data(contentsOf: URL(fileURLWithPath: path))
        let model = try NeoSpriteModelAsset(sha256: NeoSpriteModelAsset.digest(glb), glb: glb).inspect()
        let frame = NSRect(x: 0, y: 0, width: 176, height: 196)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = NeoSpriteRenderer(frame: frame, appearance: .robot, reduceMotion: true)
        window.contentView = view
        defer { window.orderOut(nil) }
        let rig = view.prepareBody(model)
        print("RIG anatomy:", rig.anatomy, "lids:", rig.lids.count, "mouth:", rig.mouth != nil)
        view.replaceBodyAppearance(with: rig)
        var dominant = [Int](repeating: 0, count: 6)
        for mesh in rig.meshes {
            for (b, w) in zip(mesh.bones, mesh.weights) {
                let best = (0..<4).max { w[$0] < w[$1] }!
                dominant[Int(b[best])] += 1
            }
        }
        print("RIG dominant bones [torso, head, lArm, rArm, lLeg, rLeg]:", dominant)
        let holderNode = view.scene?.rootNode.childNode(withName: "NeoSpriteAppliedModel", recursively: true)
        let head = view.head
        let lids = head.childNodes.filter { $0.name == "NeoSpriteAppliedEyelid" }
        let mouth = head.childNode(withName: "NeoSpriteAppliedMouth", recursively: false)
        let character = try XCTUnwrap(view.scene?.rootNode.childNode(withName: "NeoSpriteCharacter", recursively: false))

        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = view.scene
        renderer.pointOfView = view.pointOfView
        let size = CGSize(width: 352, height: 392)
        func reset() {
            for limb in view.arms + view.legs { limb.eulerAngles = SCNVector3Zero }
            head.eulerAngles = SCNVector3Zero
            character.scale = SCNVector3(1, 1, 1)
            for lid in lids { lid.isHidden = true }
            mouth?.isHidden = true
        }
        let poses: [(String, () -> Void)] = [
            ("rest", {}),
            ("walk", {
                for (i, limb) in (view.arms + view.legs).enumerated() { limb.eulerAngles.z = i % 2 == 0 ? 0.34 : -0.34 }
            }),
            ("wave", { view.arms.first { $0.position.x > 0 }?.eulerAngles.z = 1.15 }),
            ("sit", {
                character.scale = SCNVector3(0.82, 0.82, 0.82)
                for (i, leg) in view.legs.enumerated() { leg.eulerAngles = SCNVector3(-0.38, 0, i == 0 ? 0.65 : -0.65) }
            }),
            ("tilt+blink", {
                head.eulerAngles.z = 0.17
                for lid in lids { lid.isHidden = false }
            }),
            ("talk", {
                if let mouth { mouth.isHidden = false; mouth.scale.y *= 1.7 }
            }),
        ]
        let sheet = NSImage(size: NSSize(width: size.width * CGFloat(poses.count), height: size.height))
        sheet.lockFocus()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(origin: .zero, size: sheet.size).fill()
        for (index, pose) in poses.enumerated() {
            reset()
            let mouthScale = mouth?.scale
            pose.1()
            renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
                .draw(in: NSRect(x: size.width * CGFloat(index), y: 0, width: size.width, height: size.height))
            if let mouthScale { mouth?.scale = mouthScale }
        }
        sheet.unlockFocus()
        let rep = try XCTUnwrap(sheet.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: out))
    }
}
