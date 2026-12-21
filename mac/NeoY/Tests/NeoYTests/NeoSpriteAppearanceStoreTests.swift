import AppKit
import CryptoKit
import SceneKit
import Metal
import XCTest
@testable import NeoY

@MainActor
final class NeoSpriteAppearanceStoreTests: XCTestCase {
    private func setting(_ key: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        return env[key] ?? env["TEST_RUNNER_" + key]
    }

    private func fixtures() throws -> (NeoSpriteGNMAsset, NeoSpriteGNMAsset) {
        guard let location = setting("NEO_GNM_APPEARANCE_FIXTURES") else {
            throw XCTSkip("Needs two isolated genuine GNM fixtures")
        }
        let root = URL(fileURLWithPath: location)
        func asset(_ name: String) throws -> NeoSpriteGNMAsset {
            let data = try Data(contentsOf: root.appendingPathComponent(name))
            return NeoSpriteGNMAsset(sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                                     wire: data, expression: 36)
        }
        let a = try asset("A.gnm"), b = try asset("B.gnm")
        XCTAssertNotEqual(a.sha256, b.sha256)
        return (a, b)
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sprite-appearance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }

    private func uuid() -> String { UUID().uuidString.lowercased() }

    private func route() throws -> NeoSpriteStudioAppearance.Apply {
        let values = [
            "expectedRevision": 0 as Any, "requestId": uuid(), "expression": 36,
            "responseId": "resp_dots_" + String(repeating: "a", count: 48),
            "artifactId": "spv_" + String(repeating: "b", count: 48),
            "jobId": String(repeating: "c", count: 48), "sha256": String(repeating: "d", count: 64),
            "meshSHA256": String(repeating: "e", count: 64)
        ]
        let encoded = try JSONSerialization.data(withJSONObject: values)
        guard case let .apply(route) = try NeoSpriteStudioAppearance.operation(.apply, body: encoded) else {
            throw NeoSpriteStudioAppearance.Failure.invalid
        }
        var invalid = values
        invalid["path"] = "/tmp/other"
        XCTAssertThrowsError(try NeoSpriteStudioAppearance.operation(.apply, body:
            JSONSerialization.data(withJSONObject: invalid)))
        invalid = values
        invalid["expression"] = 101
        XCTAssertThrowsError(try NeoSpriteStudioAppearance.operation(.apply, body:
            JSONSerialization.data(withJSONObject: invalid)))
        return route
    }

    func testOnlyExactReadyJobMayBecomeNativeCandidate() throws {
        let selected = try route()
        let metadata: [String: Any] = ["status":"ready", "model":"Google GNM v4", "responseId":selected.responseId,
            "artifactId":selected.artifactId, "sha256":selected.sha256, "meshSHA256":selected.meshSHA256,
            "vertices":NeoSpriteGNMAsset.vertices, "triangles":NeoSpriteGNMAsset.triangles]
        XCTAssertTrue(try NeoSpriteStudioAppearance.matches(JSONSerialization.data(withJSONObject: metadata), selected))
        for field in ["artifactId", "responseId", "sha256", "meshSHA256", "status"] {
            var altered = metadata
            altered[field] = "incompatible"
            XCTAssertFalse(try NeoSpriteStudioAppearance.matches(JSONSerialization.data(withJSONObject: altered), selected))
        }
    }

    func testOnlyOwnerBrowserIntentAccepted() {
        let path = NeoSpriteStudioAppearance.Action.apply.endpoint
        let correct = ["origin":NeoPersonalBrowser.origin, "sec-fetch-site":"same-origin",
                       "x-neo-sprite-processing":"sprite-appearance-apply-v1", "content-type":"application/json"]
        let body = Data("{}".utf8)
        XCTAssertEqual(NeoSpriteStudioAppearance.rejection(.apply, method:"POST", target:path, headers:correct,
                                                            body:body, enabled:true) { false }?.status, 401)
        for field in ["origin","sec-fetch-site","x-neo-sprite-processing"] {
            var wrong = correct; wrong.removeValue(forKey:field)
            XCTAssertEqual(NeoSpriteStudioAppearance.rejection(.apply, method:"POST", target:path, headers:wrong,
                                                                body:body, enabled:true) { true }?.status, 403)
        }
        XCTAssertEqual(NeoSpriteStudioAppearance.rejection(.apply, method:"GET", target:path, headers:correct,
                                                            body:body, enabled:true) { true }?.status, 405)
    }

    func testNativeHeadSwapsInSameRendererSceneWindowAndReverts() throws {
        let (a,b) = try fixtures(), dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = NeoSpriteAppearanceStore(root:dir)
        let frame = NSRect(x: 4,y: 7,width: 176,height: 176)
        let window = NSPanel(contentRect:frame, styleMask:[.borderless], backing:.buffered, defer:false)
        let renderer = NeoSpriteRenderer(frame:frame, appearance:.robot, reduceMotion:true)
        window.contentView = renderer
        defer { window.orderOut(nil) }
        store.attach(renderer)
        let scene = try XCTUnwrap(renderer.scene)
        let character = try XCTUnwrap(scene.rootNode.childNode(withName:"NeoSpriteCharacter", recursively:false))
        let head = try XCTUnwrap(character.childNode(withName:"NeoSpriteHead", recursively:false))
        let stock = try XCTUnwrap(head.childNode(withName:"NeoSpriteBuiltInHead", recursively:false))
        let body = character.childNodes.filter {$0 !== head}.map(ObjectIdentifier.init)
        func current() -> SCNNode? { head.childNode(withName:"NeoSpriteVerifiedGNMHead", recursively:false) }
        func coordinates(_ node:SCNNode) throws -> Data {
            try XCTUnwrap(node.geometry?.sources(for:.vertex).first?.data)
        }
        let sideCaps = character.childNodes.filter {$0.name == "NeoSpriteBuiltInHeadSideCap"}
        XCTAssertEqual(sideCaps.count, 2)
        XCTAssertFalse(stock.isHidden)
        XCTAssertTrue(sideCaps.allSatisfy {!$0.isHidden})
        XCTAssertNil(current())
        let first = uuid()
        XCTAssertEqual(try store.apply(a, revision:0, requestID:first, commitment:"first").revision,1)
        let nodeA = try XCTUnwrap(current())
        let bytesA = try coordinates(nodeA)
        XCTAssertTrue(stock.isHidden)
        XCTAssertTrue(sideCaps.allSatisfy { $0.isHidden })
        XCTAssertEqual(try store.apply(a, revision:0, requestID:first, commitment:"first").revision,1)
        XCTAssertTrue(nodeA === current())
        XCTAssertThrowsError(try store.apply(b, revision:0, requestID:first, commitment:"changed"))
        XCTAssertThrowsError(try store.apply(b, revision:0, requestID:uuid(), commitment:"stale"))
        XCTAssertEqual(try store.apply(b, revision:1, requestID:uuid(), commitment:"second").revision,2)
        let nodeB = try XCTUnwrap(current())
        XCTAssertNotEqual(bytesA, try coordinates(nodeB))
        XCTAssertEqual(nodeB.geometry?.sources(for:.vertex).first?.vectorCount, NeoSpriteGNMAsset.vertices)
        XCTAssertEqual(nodeB.geometry?.elements.first?.primitiveCount, NeoSpriteGNMAsset.triangles)
        XCTAssertTrue(renderer.scene === scene)
        XCTAssertTrue(window.contentView === renderer)
        XCTAssertEqual(body, character.childNodes.filter {$0 !== head}.map(ObjectIdentifier.init))
        XCTAssertTrue(head === character.childNode(withName:"NeoSpriteHead", recursively:false))
        renderer.setPose(.wave)
        XCTAssertTrue(nodeB === current())
        renderer.setTalkingOverlay(true)
        XCTAssertTrue(nodeB === current())
        let undo = uuid()
        XCTAssertEqual(try store.revert(revision:2, requestID:undo).activeSHA256,a.sha256)
        XCTAssertEqual(try coordinates(XCTUnwrap(current())), bytesA)
        XCTAssertEqual(try store.revert(revision:2, requestID:undo).revision,3)
        XCTAssertFalse(store.snapshot().canRevert)
        let restored = NeoSpriteAppearanceStore(root:dir)
        XCTAssertEqual(restored.snapshot().activeSHA256,a.sha256)
        XCTAssertFalse(restored.snapshot().canRevert)
    }

    func testActualMetalRendererShowsTwoHeadsAndExactRevert() throws {
        let (a,b) = try fixtures(), dir = try scratch()
        defer { try? FileManager.default.removeItem(at:dir) }
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No local Metal device") }
        let store = NeoSpriteAppearanceStore(root:dir)
        let frame = NSRect(x:0,y:0,width:352,height:352)
        let renderer = NeoSpriteRenderer(frame:frame, appearance:.robot, reduceMotion:true)
        store.attach(renderer)
        let offscreen = SCNRenderer(device:device,options:nil)
        offscreen.scene = renderer.scene
        offscreen.pointOfView = renderer.pointOfView
        func pixels() throws -> (Data, Int) {
            let image = offscreen.snapshot(atTime:0, with:frame.size, antialiasingMode:.none)
            let tiff = try XCTUnwrap(image.tiffRepresentation)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:tiff))
            let png = try XCTUnwrap(bitmap.representation(using:.png,properties:[:]))
            var color = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 4) {
                    if let p = bitmap.colorAt(x:x,y:y), p.alphaComponent > 0.25 { color += 1 }
                }
            }
            return (png,color)
        }
        let stock = try pixels()
        _ = try store.apply(a,revision:0,requestID:uuid(),commitment:"rendered-a")
        let first = try pixels()
        _ = try store.apply(b,revision:1,requestID:uuid(),commitment:"rendered-b")
        let second = try pixels()
        _ = try store.revert(revision:2,requestID:uuid())
        let reverted = try pixels()
        XCTAssertGreaterThan(first.1,100)
        XCTAssertNotEqual(stock.0,first.0)
        XCTAssertNotEqual(first.0,second.0)
        XCTAssertEqual(first.0,reverted.0)
        if let location = setting("NEO_GNM_APPEARANCE_FIXTURES") {
            let root = URL(fileURLWithPath:location)
            try first.0.write(to:root.appendingPathComponent("native-synthetic-a.png"),options:[.atomic])
            try second.0.write(to:root.appendingPathComponent("native-synthetic-b.png"),options:[.atomic])
        }
    }

    func testInvalidImportsAndWriteFailureLeaveNativeAppearanceUnchanged() throws {
        let (a,b) = try fixtures(), dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("state")
        let store = NeoSpriteAppearanceStore(root:root)
        _ = try store.apply(a, revision:0, requestID:uuid(), commitment:"original")
        func mutated(_ offset:Int,_ bytes: [UInt8]) -> NeoSpriteGNMAsset {
            var damaged = b.wire
            damaged.replaceSubrange(offset..<(offset+bytes.count), with:bytes)
            return NeoSpriteGNMAsset(sha256:SHA256.hash(data:damaged).map{String(format:"%02x",$0)}.joined(),
                                     wire:damaged, expression:36)
        }
        let n = NeoSpriteGNMAsset.vertices
        for invalid in [
            mutated(0,[0,0,0,0]), mutated(12,[0,0,192,127]), mutated(12+n*48,[255,255,255,255]),
            NeoSpriteGNMAsset(sha256:b.sha256, wire:b.wire.dropLast(), expression:36)
        ] {
            XCTAssertThrowsError(try store.apply(invalid, revision:1, requestID:uuid(), commitment:"corrupt"))
            XCTAssertEqual(store.snapshot().activeSHA256,a.sha256)
        }
        let held = dir.appendingPathComponent("held")
        try FileManager.default.moveItem(at:root,to:held)
        try Data("block write".utf8).write(to:root)
        XCTAssertThrowsError(try store.apply(b, revision:1, requestID:uuid(), commitment:"disk"))
        XCTAssertEqual(store.snapshot().activeSHA256,a.sha256)
        XCTAssertEqual(store.snapshot().revision,1)
    }

    func testCorruptCurrentAssetRestoresKnownPriorWithoutMutation() throws {
        let (a,b) = try fixtures(), dir = try scratch()
        defer { try? FileManager.default.removeItem(at:dir) }
        let store = NeoSpriteAppearanceStore(root:dir)
        _ = try store.apply(a, revision:0, requestID:uuid(), commitment:"first")
        _ = try store.apply(b, revision:1, requestID:uuid(), commitment:"second")
        let file = dir.appendingPathComponent("state.json")
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any])
        var broken = try XCTUnwrap(record["active"] as? [String:Any])
        broken["sha256"] = String(repeating:"0",count:64)
        record["active"] = broken
        let patch = try JSONSerialization.data(withJSONObject:record)
        try patch.write(to:file)
        let restored = NeoSpriteAppearanceStore(root:dir)
        XCTAssertTrue(restored.snapshot().recovered)
        XCTAssertEqual(restored.snapshot().activeSHA256,a.sha256)
        XCTAssertEqual(try Data(contentsOf:file),patch)
    }

    /// Run twice under distinct test host PIDs against one disposable directory.
    func testActualProcessRestartHandoff() throws {
        guard let phase = setting("NEO_GNM_APPEARANCE_RESTART_PHASE"),
              let directory = setting("NEO_GNM_APPEARANCE_RESTART_ROOT")
        else { throw XCTSkip("Optional process-restart handoff uses explicit private paths") }
        let (a,b) = try fixtures(), root = URL(fileURLWithPath:directory)
        let store = NeoSpriteAppearanceStore(root:root)
        let marker = root.appendingPathComponent("test-pid")
        if phase == "save-and-revert" {
            XCTAssertEqual(store.snapshot().revision,0)
            _ = try store.apply(a,revision:0,requestID:uuid(),commitment:"restart-a")
            _ = try store.apply(b,revision:1,requestID:uuid(),commitment:"restart-b")
            _ = try store.revert(revision:2,requestID:uuid())
            try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to:marker)
        } else {
            XCTAssertEqual(phase,"restore")
            let old = try String(contentsOf:marker,encoding:.utf8)
            XCTAssertNotEqual(old,String(ProcessInfo.processInfo.processIdentifier))
            XCTAssertEqual(store.snapshot().revision,3)
            XCTAssertEqual(store.snapshot().activeSHA256,a.sha256)
            XCTAssertFalse(store.snapshot().canRevert)
        }
    }
}
