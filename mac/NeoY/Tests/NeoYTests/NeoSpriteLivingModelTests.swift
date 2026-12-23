import AppKit
import SceneKit
import XCTest
@testable import NeoY

@MainActor
final class NeoSpriteLivingModelTests: XCTestCase {
    /// Two joints, one square, one sparse expression, an idle loop and a hop.
    private func character(_ edit: (inout [String: Any]) -> Void = { _ in }) -> NeoSpriteModelAsset {
        var bin = Data(), views: [[String: Any]] = [], accessors: [[String: Any]] = []
        func view(_ data: Data) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": data.count])
            bin.append(data)
            return views.count - 1
        }
        func bytes<T>(_ v: [T]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }
        func accessor<T>(_ v: [T], _ type: String, _ kind: Int, _ count: Int) -> Int {
            accessors.append(["bufferView": view(bytes(v)), "componentType": kind, "type": type, "count": count])
            return accessors.count - 1
        }
        let position = accessor([Float](arrayLiteral: -0.5, 0, 0, 0.5, 0, 0, -0.5, 1, 0, 0.5, 1, 0), "VEC3", 5126, 4)
        let normal = accessor([Float](arrayLiteral: 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1), "VEC3", 5126, 4)
        let joints = accessor([UInt8](arrayLiteral: 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0), "VEC4", 5121, 4)
        let weights = accessor([Float](arrayLiteral: 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0), "VEC4", 5126, 4)
        let index = accessor([UInt16](arrayLiteral: 0, 1, 2, 2, 1, 3), "SCALAR", 5123, 6)
        let sparse: [String: Any] = ["count": 1, "indices": ["bufferView": view(bytes([UInt16(3)])), "componentType": 5123],
                                     "values": ["bufferView": view(bytes([Float(0), -0.25, 0]))]]
        accessors.append(["componentType": 5126, "type": "VEC3", "count": 4, "sparse": sparse])
        let jaw = accessors.count - 1
        var one = matrix_identity_float4x4, two = matrix_identity_float4x4
        two.columns.3 = SIMD4(0, -0.5, 0, 1)
        let bind = accessor(withUnsafeBytes(of: &one) { Array($0.bindMemory(to: Float.self)) }
                            + withUnsafeBytes(of: &two) { Array($0.bindMemory(to: Float.self)) }, "MAT4", 5126, 2)
        let time = accessor([Float(0), 1], "SCALAR", 5126, 2)
        let turn = accessor([Float(0), 0, 0, 1, 0, 0, sin(Float.pi / 4), cos(Float.pi / 4)], "VEC4", 5126, 2)
        let smile = accessor([Float(0), 1], "SCALAR", 5126, 2)
        let rise = accessor([Float(0), 0, 0, 0, 0.5, 0], "VEC3", 5126, 2)
        var doc: [String: Any] = [
            "asset": ["version": "2.0"], "buffers": [["byteLength": bin.count]], "bufferViews": views, "accessors": accessors,
            "nodes": [["name": "root", "children": [1]], ["name": "head", "translation": [0, 0.5, 0]], ["mesh": 0, "skin": 0]],
            "skins": [["joints": [0, 1], "inverseBindMatrices": bind]],
            "meshes": [["extras": ["targetNames": ["jawOpen"]],
                        "primitives": [["attributes": ["POSITION": position, "NORMAL": normal, "JOINTS_0": joints, "WEIGHTS_0": weights],
                                        "indices": index, "targets": [["POSITION": jaw]]]]]],
            "animations": [
                ["name": "idle", "samplers": [["input": time, "output": turn], ["input": time, "output": smile]],
                 "channels": [["sampler": 0, "target": ["node": 1, "path": "rotation"]], ["sampler": 1, "target": ["node": 2, "path": "weights"]]]],
                ["name": "hop", "samplers": [["input": time, "output": rise]],
                 "channels": [["sampler": 0, "target": ["node": 0, "path": "translation"]]]]]]
        edit(&doc)
        while bin.count % 4 != 0 { bin.append(0) }
        var json = try! JSONSerialization.data(withJSONObject: doc)
        while json.count % 4 != 0 { json.append(0x20) }
        func word(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).littleEndian) { Data($0) } }
        let glb = word(0x4654_6C67) + word(2) + word(28 + json.count + bin.count)
            + word(json.count) + word(0x4E4F_534A) + json + word(bin.count) + word(0x004E_4942) + bin
        return NeoSpriteModelAsset(sha256: NeoSpriteModelAsset.digest(glb), glb: glb)
    }

    private func body(_ asset: NeoSpriteModelAsset? = nil) throws -> NeoSpriteLivingBody {
        let living = try XCTUnwrap((asset ?? character()).inspect().living)
        return NeoSpriteLivingBody(living, fittingMin: SCNVector3(-1, -1, -1), max: SCNVector3(1, 1, 1))
    }

    private func head(_ body: NeoSpriteLivingBody) throws -> SCNNode {
        try XCTUnwrap(body.node.childNode(withName: "head", recursively: true))
    }

    private func jaw(_ body: NeoSpriteLivingBody) throws -> Float {
        let mesh = try XCTUnwrap(body.node.childNodes.first { $0.morpher != nil })
        return try XCTUnwrap(mesh.morpher).weights[0].floatValue
    }

    func testReadsSkeletonExpressionsAndClips() throws {
        let model = try character().inspect()
        let living = try XCTUnwrap(model.living)
        XCTAssertEqual([model.vertices, model.triangles], [4, 2])
        XCTAssertEqual(living.shapeNames, ["jawOpen"])
        XCTAssertEqual(Set(living.clips.keys), ["idle", "hop"])
        XCTAssertEqual(living.parts[0].shapes[0].index, [3])
        XCTAssertEqual(living.parts[0].shapes[0].offset, [SIMD3(0, -0.25, 0)])
    }

    func testFitsTheSpriteAndStandsOnItsFeet() throws {
        let b = try body()
        XCTAssertEqual(b.node.simdScale.y, 2, accuracy: 1e-5)
        XCTAssertEqual(b.node.simdPosition.y, -1, accuracy: 1e-5)
    }

    func testClipMovesBonesAndFaceTogether() throws {
        let b = try body()
        b.advance(0.5)
        XCTAssertEqual(try head(b).simdOrientation.angle, .pi / 4, accuracy: 0.01)
        XCTAssertEqual(try jaw(b), 0.5, accuracy: 0.01)
    }

    func testCrossfadeStartsWhereTheOldPoseWas() throws {
        let b = try body()
        b.advance(0.5)
        let before = try head(b).simdOrientation.angle
        b.play("hop", then: "idle")
        b.advance(0.001)
        XCTAssertEqual(try head(b).simdOrientation.angle, before, accuracy: 0.02)
        b.advance(0.4)
        XCTAssertEqual(try head(b).simdOrientation.angle, 0, accuracy: 0.02)
    }

    func testOneShotReturnsToIdleAndUnknownClipIsSafe() throws {
        let b = try body()
        b.play("hop", then: "idle")
        for _ in 0..<40 { b.advance(1 / 30) }
        XCTAssertEqual(b.clip, "idle")
        b.play("never-made")
        XCTAssertEqual(b.clip, "idle")
    }

    func testMouthCueAddsToTheClipAndEndsWithSpeech() throws {
        let b = try body()
        b.setTalking(true)
        b.setMouth(NeoSpriteChibiRig.MouthShape.open.expression)
        b.advance(0.001)
        XCTAssertEqual(try jaw(b), 0.62, accuracy: 0.01)
        b.setTalking(false)
        b.advance(0.001)
        XCTAssertLessThan(try jaw(b), 0.02)
    }

    func testRendererUsesLivingBodyAndRestoresTheRobot() throws {
        let view = NeoSpriteRenderer(frame: NSRect(x: 0, y: 0, width: 120, height: 120), appearance: .robot, reduceMotion: true)
        view.replaceBodyAppearance(with: view.prepareBody(try character().inspect()))
        let b = try XCTUnwrap(view.livingBody)
        view.setPose(.jump)
        XCTAssertEqual(b.clip, "hop")
        view.replaceBodyAppearance(with: nil)
        XCTAssertNil(view.livingBody)
        XCTAssertNil(b.node.parent)
    }

    func testEveryPoseHasAPerformance() {
        let poses: [NeoSpritePose] = [.idle, .walk, .run, .jump, .working, .listening, .speaking, .recovering,
                                      .glide, .orbit, .hover, .wave, .twirl, .sit, .observe, .peek]
        XCTAssertTrue(poses.allSatisfy { !$0.performance.clip.isEmpty && $0.performance.speed > 0 })
    }

    func testRejectsDamagedCharacters() {
        func fails(_ name: String, _ edit: @escaping (inout [String: Any]) -> Void) {
            XCTAssertThrowsError(try character(edit).inspect(), name)
        }
        fails("cyclic skeleton") { doc in
            doc["nodes"] = [["name": "root", "children": [1]], ["name": "head", "children": [0]], ["mesh": 0, "skin": 0]]
        }
        fails("joint outside nodes") { $0["skins"] = [["joints": [0, 9], "inverseBindMatrices": 6]] }
        fails("no idle clip") { doc in
            var a = doc["animations"] as! [[String: Any]]
            a.removeFirst()
            doc["animations"] = a
        }
        fails("accessor past its view") { doc in
            var a = doc["accessors"] as! [[String: Any]]
            a[0]["count"] = 4_000
            doc["accessors"] = a
        }
        fails("view past the file") { doc in
            var v = doc["bufferViews"] as! [[String: Any]]
            v[0]["byteOffset"] = 1 << 40
            doc["bufferViews"] = v
        }
        fails("unnamed expression") { doc in
            var m = doc["meshes"] as! [[String: Any]]
            m[0]["extras"] = nil
            doc["meshes"] = m
        }
    }
}
