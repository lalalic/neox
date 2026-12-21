import AppKit
import CryptoKit
import SceneKit
import XCTest
@testable import NeoY

@MainActor
final class NeoSpriteAppearanceStoreTests: XCTestCase {
    /// A tiny but complete Studio GLB: one tetrahedron, normals, UVs and optional PNG texture.
    private func asset(_ size: Float, textured: Bool = true, mutate: ((inout [String: Any]) -> Void)? = nil)
        throws -> NeoSpriteModelAsset {
        var bin = Data(), views: [[String: Any]] = []
        func add(_ data: Data) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": data.count])
            bin.append(data)
            return views.count - 1
        }
        func floats(_ v: [Float]) -> Data { v.withUnsafeBufferPointer { Data(buffer: $0) } }
        let position = add(floats([0, 0, 0, size, 0, 0, 0, size, 0, 0, 0, size]))
        let normal = add(floats([0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]))
        let uv = add(floats([0, 0, 1, 0, 0, 1, 1, 1]))
        let index = add([UInt32]([0, 1, 2, 0, 1, 3, 0, 2, 3, 1, 2, 3]).withUnsafeBufferPointer { Data(buffer: $0) })
        var material: [String: Any] = ["pbrMetallicRoughness": [String: Any]()]
        var doc: [String: Any] = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
            "meshes": [["primitives": [["attributes": ["POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2],
                                         "indices": 3, "material": 0]]]],
            "accessors": [
                ["bufferView": position, "componentType": 5126, "count": 4, "type": "VEC3"],
                ["bufferView": normal, "componentType": 5126, "count": 4, "type": "VEC3"],
                ["bufferView": uv, "componentType": 5126, "count": 4, "type": "VEC2"],
                ["bufferView": index, "componentType": 5125, "count": 12, "type": "SCALAR"]
            ]
        ]
        if textured {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            doc["images"] = [["bufferView": add(png), "mimeType": "image/png"]]
            doc["textures"] = [["source": 0]]
            material["pbrMetallicRoughness"] = ["baseColorTexture": ["index": 0]]
        }
        doc["materials"] = [material]
        doc["bufferViews"] = views
        mutate?(&doc)
        while bin.count % 4 != 0 { bin.append(0) }
        doc["buffers"] = [["byteLength": bin.count]]
        var json = try JSONSerialization.data(withJSONObject: doc)
        while json.count % 4 != 0 { json.append(0x20) }
        var glb = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { glb.append(contentsOf: $0) } }
        glb.append(contentsOf: Array("glTF".utf8)); u32(2); u32(12 + 8 + json.count + 8 + bin.count)
        u32(json.count); u32(0x4E4F_534A); glb.append(json)
        u32(bin.count); u32(0x004E_4942); glb.append(bin)
        return NeoSpriteModelAsset(sha256: NeoSpriteModelAsset.digest(glb), glb: glb)
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sprite-appearance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    private func uuid() -> String { UUID().uuidString.lowercased() }

    private func route() throws -> NeoSpriteStudioAppearance.Apply {
        let values: [String: Any] = [
            "expectedRevision": 0, "requestId": uuid(),
            "responseId": "resp_dots_" + String(repeating: "a", count: 48),
            "artifactId": "spv_" + String(repeating: "b", count: 48),
            "jobId": String(repeating: "c", count: 48), "sha256": String(repeating: "d", count: 64),
            "meshSHA256": String(repeating: "e", count: 64)
        ]
        let encoded = try JSONSerialization.data(withJSONObject: values)
        guard case let .apply(route) = try NeoSpriteStudioAppearance.operation(.apply, body: encoded) else {
            throw NeoSpriteStudioAppearance.Failure.invalid
        }
        for extra in ["path", "expression"] {
            var invalid = values
            invalid[extra] = extra == "path" ? "/tmp/other" : 36
            XCTAssertThrowsError(try NeoSpriteStudioAppearance.operation(.apply, body:
                JSONSerialization.data(withJSONObject: invalid)))
        }
        return route
    }

    func testOnlyExactReadyModelMayBecomeNativeCandidate() throws {
        let selected = try route()
        let metadata: [String: Any] = ["status": "ready", "model": NeoSpriteStudioGNM.model, "format": "glb",
            "responseId": selected.responseId, "artifactId": selected.artifactId, "sha256": selected.sha256,
            "meshSHA256": selected.meshSHA256, "vertices": 4, "triangles": 4]
        XCTAssertTrue(try NeoSpriteStudioAppearance.matches(JSONSerialization.data(withJSONObject: metadata), selected))
        for field in ["artifactId", "responseId", "sha256", "meshSHA256", "status", "model", "format"] {
            var altered = metadata
            altered[field] = "incompatible"
            XCTAssertFalse(try NeoSpriteStudioAppearance.matches(JSONSerialization.data(withJSONObject: altered), selected))
        }
    }

    func testOnlyOwnerBrowserIntentAccepted() {
        let path = NeoSpriteStudioAppearance.Action.apply.endpoint
        let correct = ["origin": NeoPersonalBrowser.origin, "sec-fetch-site": "same-origin",
                       "x-neo-sprite-processing": "sprite-appearance-apply-v1", "content-type": "application/json"]
        let body = Data("{}".utf8)
        XCTAssertEqual(NeoSpriteStudioAppearance.rejection(.apply, method: "POST", target: path, headers: correct,
                                                            body: body, enabled: true) { false }?.status, 401)
        for field in ["origin", "sec-fetch-site", "x-neo-sprite-processing"] {
            var wrong = correct; wrong.removeValue(forKey: field)
            XCTAssertEqual(NeoSpriteStudioAppearance.rejection(.apply, method: "POST", target: path, headers: wrong,
                                                                body: body, enabled: true) { true }?.status, 403)
        }
        XCTAssertEqual(NeoSpriteStudioAppearance.rejection(.apply, method: "GET", target: path, headers: correct,
                                                            body: body, enabled: true) { true }?.status, 405)
    }

    func testGLBInspectionAcceptsStudioOutputAndRejectsMalformedModels() throws {
        let good = try asset(1).inspect()
        XCTAssertEqual(good.vertices, 4)
        XCTAssertEqual(good.triangles, 4)
        XCTAssertNotNil(good.texture)
        XCTAssertNil(try asset(1, textured: false).inspect().texture)

        let a = try asset(1)
        XCTAssertThrowsError(try NeoSpriteModelAsset(sha256: String(repeating: "0", count: 64), glb: a.glb).inspect())
        let truncated = a.glb.dropLast(4)
        XCTAssertThrowsError(try NeoSpriteModelAsset(sha256: NeoSpriteModelAsset.digest(truncated), glb: truncated).inspect())
        XCTAssertThrowsError(try asset(1) { doc in
            var accessors = doc["accessors"] as! [[String: Any]]
            accessors[3]["count"] = 1_000
            doc["accessors"] = accessors
        }.inspect())
        XCTAssertThrowsError(try asset(.nan).inspect())
        XCTAssertThrowsError(try asset(1) { $0["extensionsRequired"] = ["KHR_draco_mesh_compression"] }.inspect())
    }

    func testModelReplacesBodyInSameRendererAndReverts() throws {
        let a = try asset(1), b = try asset(2), dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NeoSpriteAppearanceStore(root: dir)
        let frame = NSRect(x: 4, y: 7, width: 176, height: 176)
        let window = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let renderer = NeoSpriteRenderer(frame: frame, appearance: .chibiPrototype, reduceMotion: true)
        window.contentView = renderer
        defer { window.orderOut(nil) }
        store.attach(renderer)
        let scene = try XCTUnwrap(renderer.scene)
        let character = try XCTUnwrap(scene.rootNode.childNode(withName: "NeoSpriteCharacter", recursively: false))
        let builtIn = character.childNodes
        func current() -> SCNNode? { character.childNode(withName: "NeoSpriteAppliedModel", recursively: false) }
        func vertices(_ holder: SCNNode?) -> Data? {
            holder?.childNodes.first?.geometry?.sources(for: .vertex).first?.data
        }
        XCTAssertNil(current())
        XCTAssertTrue(builtIn.allSatisfy { !$0.isHidden })

        let first = uuid()
        XCTAssertEqual(try store.apply(a, revision: 0, requestID: first, commitment: "first").activeSHA256, a.sha256)
        let nodeA = try XCTUnwrap(current())
        // No stock mesh stays visible: joints stay (they drive the skin), their meshes hide.
        XCTAssertTrue(builtIn.allSatisfy { $0.isHidden || ($0.geometry == nil && $0.childNodes.allSatisfy(\.isHidden)) })
        XCTAssertTrue(try XCTUnwrap(current()).childNodes.allSatisfy { $0.skinner != nil })
        XCTAssertEqual(try store.apply(a, revision: 0, requestID: first, commitment: "first").revision, 1)
        XCTAssertTrue(nodeA === current())
        XCTAssertThrowsError(try store.apply(b, revision: 0, requestID: first, commitment: "changed"))
        XCTAssertThrowsError(try store.apply(b, revision: 0, requestID: uuid(), commitment: "stale"))
        XCTAssertEqual(try store.apply(b, revision: 1, requestID: uuid(), commitment: "second").revision, 2)
        XCTAssertFalse(nodeA === current(), "a new model is rigged and installed")
        XCTAssertTrue(renderer.scene === scene)
        renderer.setPose(.wave)
        XCTAssertNotNil(current())

        // The fitted model occupies the built-in Sprite's height.
        let (lo, hi) = try XCTUnwrap(current()).boundingBox
        XCTAssertGreaterThan(hi.y - lo.y, 0.5)

        XCTAssertEqual(try store.revert(revision: 2, requestID: uuid()).activeSHA256, a.sha256)
        XCTAssertEqual(vertices(current()), vertices(nodeA))
        XCTAssertFalse(store.snapshot().canRevert)
        let models = dir.appendingPathComponent("models")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: models.path), [a.sha256 + ".glb"])

        // A restart reads the same verified model back.
        let reopened = NeoSpriteAppearanceStore(root: dir)
        XCTAssertEqual(reopened.snapshot().activeSHA256, a.sha256)
        XCTAssertEqual(reopened.snapshot().revision, 3)
        XCTAssertFalse(reopened.snapshot().recovered)
    }

    func testRevertToBuiltInAndRetiredHeadRecordKeepsRevision() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacy = #"{"version":1,"revision":7,"active":null,"undo":null,"last":null}"#
        let state = dir.appendingPathComponent("state.json")
        XCTAssertTrue(FileManager.default.createFile(atPath: state.path, contents: Data(legacy.utf8),
                                                     attributes: [.posixPermissions: 0o600]))
        let store = NeoSpriteAppearanceStore(root: dir)
        XCTAssertEqual(store.snapshot().revision, 7)
        XCTAssertNil(store.snapshot().activeSHA256)
        XCTAssertTrue(store.snapshot().storageAvailable)
        let a = try asset(1)
        XCTAssertEqual(try store.apply(a, revision: 7, requestID: uuid(), commitment: "x").activeSHA256, a.sha256)
        XCTAssertNil(try store.revert(revision: 8, requestID: uuid()).activeSHA256)
        XCTAssertThrowsError(try store.revert(revision: 9, requestID: uuid()))
    }

    func testCorruptCurrentModelFallsBackToPriorWithoutMutation() throws {
        let a = try asset(1), b = try asset(2), dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NeoSpriteAppearanceStore(root: dir)
        _ = try store.apply(a, revision: 0, requestID: uuid(), commitment: "a")
        _ = try store.apply(b, revision: 1, requestID: uuid(), commitment: "b")
        let file = dir.appendingPathComponent("models/\(b.sha256).glb")
        try Data("not a model".utf8).write(to: file)
        let record = try Data(contentsOf: dir.appendingPathComponent("state.json"))
        let reopened = NeoSpriteAppearanceStore(root: dir)
        XCTAssertEqual(reopened.snapshot().activeSHA256, a.sha256)
        XCTAssertTrue(reopened.snapshot().recovered)
        XCTAssertFalse(reopened.snapshot().canRevert)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("state.json")), record)
    }
}
