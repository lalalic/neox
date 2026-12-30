import XCTest
@testable import NeoY

@MainActor
final class DigitalHumanSiteTests: XCTestCase {
    private let origin = NeoPersonalBrowser.origin

    private func tempLab(methods: [DigitalHumanMethod] = []) throws -> (DigitalHumanLab, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (DigitalHumanLab(directory: root.appendingPathComponent("lab"), methods: methods), root)
    }

    private func method(_ id: String, free: Bool = false, perSecond: Double = 0.01, argv: [String]? = ["true"]) -> DigitalHumanMethod {
        DigitalHumanMethod(id: id, name: id, family: "lip_sync", provider: "test", runsOn: "test", free: free,
                           usdPerOutputSecond: perSecond, usdPerInputVideoSecond: nil, inputVideoBilledMaxS: nil,
                           estWallSPerOutputS: nil, estWallFixedS: nil, maxVoiceS: 10, keepsBackground: true,
                           needs: ["video", "voice"], pros: [], cons: [], argv: argv, note: nil)
    }

    func testRoutes() {
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/"), .page)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human"), .page)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/app.mjs"), .page)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/model-viewer.mjs"), .page)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/style.css"), .page)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/api/status"), .status)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/api/command"), .command)
        XCTAssertEqual(DigitalHumanSite.route("/digital-human/media/r/x"), .media("r/x"))
        XCTAssertNil(DigitalHumanSite.route("/digital-human/other.js"))
        XCTAssertTrue(DigitalHumanSite.owns("/digital-human/x"))
        XCTAssertFalse(DigitalHumanSite.owns("/recording-plan/"))
    }

    func testAPIRequiresSameOriginIntentAndSignIn() {
        let good = ["sec-fetch-site": "same-origin", "x-neo-digital-human": "v1", "origin": origin, "content-type": "application/json"]
        let body = Data("{\"command\":\"read_log\"}".utf8)
        XCTAssertNil(DigitalHumanSite.rejection(.status, method: "GET", headers: good, body: nil) { true })
        XCTAssertNil(DigitalHumanSite.rejection(.command, method: "POST", headers: good, body: body) { true })
        XCTAssertEqual(DigitalHumanSite.rejection(.command, method: "POST", headers: good, body: body) { false }?.status, 401)
        var cross = good; cross["sec-fetch-site"] = "cross-site"
        XCTAssertEqual(DigitalHumanSite.rejection(.command, method: "POST", headers: cross, body: body) { true }?.status, 403)
        var noIntent = good; noIntent["x-neo-digital-human"] = nil
        XCTAssertEqual(DigitalHumanSite.rejection(.status, method: "GET", headers: noIntent, body: nil) { true }?.status, 403)
        var otherIntent = good; otherIntent["x-neo-digital-human"] = nil; otherIntent["x-neo-recording-plan"] = "v1"
        XCTAssertEqual(DigitalHumanSite.rejection(.command, method: "POST", headers: otherIntent, body: body) { true }?.status, 403)
        var otherOrigin = good; otherOrigin["origin"] = "https://evil.example"
        XCTAssertEqual(DigitalHumanSite.rejection(.command, method: "POST", headers: otherOrigin, body: body) { true }?.status, 403)
        XCTAssertEqual(DigitalHumanSite.rejection(.command, method: "GET", headers: good, body: nil) { true }?.status, 405)
        let media = ["sec-fetch-site": "same-origin", "sec-fetch-dest": "video"]
        XCTAssertNil(DigitalHumanSite.rejection(.media("s/x"), method: "GET", headers: media, body: nil) { true })
        XCTAssertEqual(DigitalHumanSite.rejection(.media("s/x"), method: "GET", headers: ["sec-fetch-dest": "video"], body: nil) { true }?.status, 403)
        XCTAssertEqual(DigitalHumanSite.rejection(.media("s/x"), method: "GET", headers: ["sec-fetch-site": "same-origin", "sec-fetch-dest": "document"], body: nil) { true }?.status, 403)
    }

    func testVideoRetalkResumeRequiresPrivateExactReceiptAndExistingRun() throws {
        let (lab, root) = try tempLab()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = "r-1230-084649-0f5c"
        var run = DigitalHumanRun(id: id, method: "videoretalk-bailian", status: "failed", createdAt: Date())
        let dir = lab.runDirectory(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let receipt = dir.appendingPathComponent("videoretalk-receipt.json")
        XCTAssertFalse(lab.canResumeVideoRetalk(run))
        let task = "12345678-aaaa-bbbb-cccc-123456789abc"
        func write(_ status: String, _ mode: Int = 0o600) throws {
            let data = try JSONSerialization.data(withJSONObject: ["state": status, "task_id": task])
            try data.write(to: receipt)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: receipt.path)
        }
        try write("RUNNING", 0o644); XCTAssertFalse(lab.canResumeVideoRetalk(run))
        try write("RUNNING"); XCTAssertTrue(lab.canResumeVideoRetalk(run))
        run.status = "cancelled"; XCTAssertTrue(lab.canResumeVideoRetalk(run))
        run.status = "running"; XCTAssertFalse(lab.canResumeVideoRetalk(run))
        run.status = "failed"
        try write("FAILED"); XCTAssertFalse(lab.canResumeVideoRetalk(run))
        try write("SUCCEEDED"); XCTAssertTrue(lab.canResumeVideoRetalk(run))
        run.method = "happywan-r2v"; XCTAssertFalse(lab.canResumeVideoRetalk(run))
        XCTAssertThrowsError(try lab.resumeVideoRetalk(id)) // no persisted run in lab
    }

    func testBundledMethodsDecodeAndOnlyRemoteRunnersAreRunnable() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/DigitalHumanMethods.json")
        let methods = DigitalHumanLab.decodeMethods(try Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(methods.count, 6)
        XCTAssertEqual(Set(methods.map(\.id)).count, methods.count)
        for m in methods where m.runnable && !m.worknodeComposite {
            XCTAssertEqual(Array(m.argv!.prefix(2)), ["zsh", "{scripts}/neo-dh-run.sh"], m.id)
            XCTAssertEqual(m.argv![2], m.id)
            XCTAssertFalse(m.pros.isEmpty || m.cons.isEmpty, m.id)
        }
        XCTAssertTrue(methods.contains { $0.id == "infinitetalk-kaggle" && $0.free })
        let gnm = try XCTUnwrap(methods.first { $0.id == "gnm-v4-worknode" })
        XCTAssertEqual(gnm.family, "lip_sync")
        XCTAssertTrue(gnm.runnable)
        XCTAssertTrue(gnm.keepsBackground)
        XCTAssertTrue(gnm.worknodeComposite)
        XCTAssertEqual(gnm.needs, ["video", "voice"])
        XCTAssertTrue(gnm.free)
        let maya = try XCTUnwrap(methods.first { $0.id == "gnm-maya-worknode" })
        XCTAssertTrue(maya.runnable && maya.worknodeComposite && maya.keepsBackground && maya.free)
        XCTAssertEqual(maya.needs, gnm.needs)
        XCTAssertEqual(maya.maxVoiceS, gnm.maxVoiceS)
        let wan = try XCTUnwrap(methods.first { $0.id == "happywan-r2v" })
        XCTAssertEqual(wan.estimate(voiceS: 10, videoS: 8), 0.084 * 15, accuracy: 0.001)
    }

    func testOwnerLocalMethodsRejectExecutableOrWorldReadableConfig() throws {
        let (_, root) = try tempLab()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("owner-methods.json")
        var valid = method("personal-fixture", free: true, argv: nil)
        valid.provider = "worknode-personal"
        var invalid = valid; invalid.id = "personal-unsafe"; invalid.argv = ["untrusted"]
        var traversal = valid; traversal.id = "personal-../other"
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let values = try [valid,invalid,traversal].map { try JSONSerialization.jsonObject(with: encoder.encode($0)) }
        let data = try JSONSerialization.data(withJSONObject: ["methods":values])
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertTrue(DigitalHumanLab.ownerMethods(directory: root).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        XCTAssertEqual(DigitalHumanLab.ownerMethods(directory: root).map(\.id), ["personal-fixture"])
    }

    func testSourcesMediaAndPaidRunNeedsConfirmedCost() async throws {
        let (lab, root) = try tempLab(methods: [method("paid"), method("free", free: true, perSecond: 0)])
        defer { try? FileManager.default.removeItem(at: root) }
        let video = root.appendingPathComponent("me.mp4"), voice = root.appendingPathComponent("me.wav"), text = root.appendingPathComponent("x.txt")
        for f in [video, voice, text] { try Data("x".utf8).write(to: f) }
        let v = try await lab.addSource(path: video.path, kind: nil, label: "自拍")
        let a = try await lab.addSource(path: voice.path, kind: "voice", label: nil)
        XCTAssertEqual(v.kind, "video"); XCTAssertEqual(a.kind, "voice"); XCTAssertEqual(a.label, "me.wav")
        let again = try await lab.addSource(path: video.path, kind: nil, label: nil)
        XCTAssertEqual(again.id, v.id)
        do { _ = try await lab.addSource(path: text.path, kind: nil, label: nil); XCTFail("text accepted") } catch {}
        do { _ = try await lab.addSource(path: voice.path + ".missing.wav", kind: nil, label: nil); XCTFail("missing accepted") } catch {}
        do { _ = try await lab.addSource(path: video.path, kind: "voice", label: nil); XCTFail("wrong kind accepted") } catch {}
        XCTAssertEqual(lab.mediaURL("s/\(v.id)")?.path, video.resolvingSymlinksInPath().path)
        XCTAssertNil(lab.mediaURL("s/../x"))
        XCTAssertNil(lab.mediaURL("r/nothing"))
        XCTAssertNil(lab.mediaURL("s/\(v.id)/extra"))

        // Invalid input has no valid quote; an actual start rejects it even with a confirmed amount.
        XCTAssertEqual(lab.estimate(method: method("paid"), video: v.id, voice: a.id), 0)
        XCTAssertEqual(method("paid").estimate(voiceS: 5, videoS: nil), 0.05, accuracy: 0.0001)
        do { _ = try await lab.start(method: "paid", video: v.id, voice: a.id, prompt: nil, confirmUSD: 2); XCTFail("invalid paid input submitted") } catch {}
        do { _ = try await lab.start(method: "external-none", video: v.id, voice: a.id, prompt: nil, confirmUSD: nil); XCTFail("unknown method") } catch {}
        do { _ = try await lab.start(method: "free", video: nil, voice: a.id, prompt: nil, confirmUSD: nil); XCTFail("missing video") } catch {}
    }

    func testModelSourceIsPrivateAndNotAVideoInput() async throws {
        let (lab, root) = try tempLab(methods: [method("free", free: true)])
        defer { try? FileManager.default.removeItem(at: root) }
        let f = root.appendingPathComponent("head.glb")
        var bin = [Float](arrayLiteral: 0,0,0, 1,0,0, 0,1,0).withUnsafeBufferPointer { Data(buffer: $0) }
        bin.append([UInt32](arrayLiteral: 0,1,2).withUnsafeBufferPointer { Data(buffer: $0) })
        let doc: [String: Any] = [
            "asset": ["version": "2.0"], "buffers": [["byteLength": bin.count]],
            "bufferViews": [["buffer":0,"byteOffset":0,"byteLength":36],["buffer":0,"byteOffset":36,"byteLength":12]],
            "accessors": [["bufferView":0,"componentType":5126,"count":3,"type":"VEC3"],
                          ["bufferView":1,"componentType":5125,"count":3,"type":"SCALAR"]],
            "meshes": [["primitives": [["attributes":["POSITION":0],"indices":1]]]]
        ]
        var json = try JSONSerialization.data(withJSONObject: doc)
        while json.count % 4 != 0 { json.append(32) }
        var glb = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { glb.append(contentsOf: $0) } }
        u32(0x46546c67); u32(2); u32(28+json.count+bin.count)
        u32(json.count); u32(0x4e4f534a); glb.append(json)
        u32(bin.count); u32(0x004e4942); glb.append(bin)
        try glb.write(to: f)
        let asset = try await lab.addSource(path: f.path, kind: "model", label: "GNM head")
        XCTAssertEqual(asset.kind, "model"); XCTAssertNil(asset.durationS)
        XCTAssertEqual(lab.mediaURL("s/\(asset.id)")?.path, f.resolvingSymlinksInPath().path)
        do { _ = try await lab.start(method: "free", video: asset.id, voice: nil, prompt: nil, confirmUSD: nil); XCTFail("model accepted as video") } catch {}
        let headers = ["sec-fetch-site":"same-origin", "sec-fetch-dest":"empty"]
        XCTAssertNil(DigitalHumanSite.rejection(.media("s/\(asset.id)"), method: "GET", headers: headers, body: nil) { true })
        XCTAssertEqual(DigitalHumanSite.rejection(.media("s/\(asset.id)"), method: "GET", headers: headers, body: nil) { false }?.status, 401)
        let invalid = root.appendingPathComponent("invalid.glb")
        try Data("invalid".utf8).write(to: invalid)
        do { _ = try await lab.addSource(path: invalid.path, kind: "model", label: nil); XCTFail("invalid model accepted") } catch {}
    }

    func testRatingsSummaryAndImport() async throws {
        let (lab, root) = try tempLab(methods: [method("paid")])
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a.mp4"), b = root.appendingPathComponent("b.mp4")
        let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let ffmpeg else { throw XCTSkip("requires local ffmpeg") }
        for f in [a, b] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: ffmpeg)
            p.arguments = ["-v", "error", "-f", "lavfi", "-i", "color=c=blue:s=64x64:r=25", "-t", "1", "-c:v", "libx264", f.path]
            try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0)
        }
        let cheap = try await lab.importResult(path: a.path, method: "paid", label: nil, video: nil, voice: nil, costUSD: 0.1, wallS: 60, notes: nil)
        let dear = try await lab.importResult(path: b.path, method: nil, label: "HeyGen", video: nil, voice: nil, costUSD: 2, wallS: nil, notes: "n")
        XCTAssertEqual(dear.methodName, "HeyGen"); XCTAssertEqual(dear.method, "external"); XCTAssertEqual(cheap.methodName, "paid")
        XCTAssertEqual(lab.mediaURL("r/\(cheap.id)")?.path, a.resolvingSymlinksInPath().path)
        try lab.rate(cheap.id, ratings: ["lip_sync": 4, "realism": 4], notes: "ok")
        try lab.rate(dear.id, ratings: ["overall": 5], notes: nil)
        XCTAssertThrowsError(try lab.rate(dear.id, ratings: ["overall": 6], notes: nil))
        XCTAssertEqual(lab.run(cheap.id)?.ratings.mean, 4)
        XCTAssertEqual(lab.summary()["best_quality"] as? String, dear.id)
        XCTAssertEqual(lab.summary()["best_value"] as? String, cheap.id)
        // The page clears a score by sending JSON null.
        let clear = Data("{\"command\":\"rate_run\",\"args\":{\"run_id\":\"\(dear.id)\",\"overall\":null}}".utf8)
        let reply = await DigitalHumanSite.perform(clear, lab: lab)
        XCTAssertEqual(reply.status, 200)
        XCTAssertNil(lab.run(dear.id)?.ratings.overall)
        XCTAssertNil(lab.run(dear.id)?.ratings.mean)
        // Saved and read back.
        let again = DigitalHumanLab(directory: lab.directory, methods: lab.methods)
        XCTAssertEqual(again.lab.runs.count, 2)
        XCTAssertEqual(again.run(cheap.id)?.notes, "ok")
        try again.deleteRun(dear.id)
        XCTAssertNil(again.run(dear.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path), "an imported file is never deleted")
    }

    func testStatusObjectShape() throws {
        let (lab, root) = try tempLab(methods: [method("paid")])
        defer { try? FileManager.default.removeItem(at: root) }
        let status = DigitalHumanSite.statusObject(lab: lab)
        XCTAssertEqual(status["page_url"] as? String, DigitalHumanSite.pageURL.absoluteString)
        XCTAssertEqual((status["methods"] as? [[String: Any]])?.first?["runnable"] as? Bool, true)
        XCTAssertEqual((status["runs"] as? [Any])?.count, 0)
    }
}
