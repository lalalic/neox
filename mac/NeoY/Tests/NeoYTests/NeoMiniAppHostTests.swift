import Network
import XCTest
@testable import NeoY

/// A loopback stand-in for an app server: keeps the raw request, sends a fixed answer.
private final class FakeServer: @unchecked Sendable {
    private let listener: NWListener, lock = NSLock()
    private var seen: [String] = []
    var answer = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nSet-Cookie: evil=1\r\nContent-Length: 11\r\nConnection: close\r\n\r\n{\"ok\":true}"
    var requests: [String] { lock.withLock { seen } }
    var port: UInt16 { listener.port!.rawValue }
    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                guard let self else { return }
                self.lock.withLock { self.seen.append(String(decoding: data ?? Data(), as: UTF8.self)) }
                c.send(content: Data(self.answer.utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        let ready = XCTestExpectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        _ = await XCTWaiter.fulfillment(of: [ready], timeout: 5)
    }
    deinit { listener.cancel() }
}

final class NeoMiniAppHostTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)
    private let nav = ["sec-fetch-mode": "navigate", "sec-fetch-dest": "document"]
    private var home: URL!
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("mini-\(UUID().uuidString)")
        for id in ["demo-app", "solo-app"] {
            let web = home.appendingPathComponent("versions/mini-apps/\(id)/\(digest)/web")
            for area in ["owner", "guest"] {
                try FileManager.default.createDirectory(at: web.appendingPathComponent(area), withIntermediateDirectories: true)
                try Data("\(id)-\(area)".utf8).write(to: web.appendingPathComponent(area + "/index.html"))
                try Data("js".utf8).write(to: web.appendingPathComponent(area + "/app.mjs"))
            }
            let data = home.appendingPathComponent("data/mini-apps/\(id)/files")
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let guest = id == "demo-app"
            try Data(#"{"schema":1,"id":"\#(id)","title":"<b>\#(id)","detail":"d","mark":"D","color":"mint","guest":\#(guest),"server":"server/main.mjs"}"#.utf8)
                .write(to: web.deletingLastPathComponent().appendingPathComponent("mini-app.json"))
            try Data(#"{"id":"\#(id)","active":"\#(digest)"}"#.utf8).write(to: data.deletingLastPathComponent().appendingPathComponent("install.json"))
        }
    }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func connect(_ port: UInt16, id: String = "demo-app") throws {
        try Data(#"{"port":\#(port),"token":"run-token","digest":"\#(digest)"}"#.utf8).write(to: home.appendingPathComponent("data/mini-apps/\(id)/run.json"))
    }
    private func api(_ extra: [String: String] = [:]) -> [String: String] {
        ["sec-fetch-site": "same-origin", "sec-fetch-dest": "empty", "x-neo-app": "1", "origin": NeoPersonalBrowser.origin, "content-type": "application/json"].merging(extra) { _, n in n }
    }
    private func call(_ path: String, _ headers: [String: String], method: String = "GET", body: String? = nil, owner: Bool = false,
                      start: @escaping NeoMiniAppHost.Start = { _ in false }) async -> (Int, String, [String: String]) {
        let host = NeoMiniAppHost(home: home, start: start)
        switch await host.respond(method: method, path: path, headers: headers, body: body.map { Data($0.utf8) }, owner: { _ in
            owner ? NeoPersonalBrowser.Proof(capability: "c", dashboardCSRF: "d", cookie: nil) : nil
        }) {
        case .reply(let r): return (r.status, String(decoding: r.body ?? Data(), as: UTF8.self), r.headers.merging(["type": r.contentType]) { a, _ in a })
        case .file(_, let path): return (299, path, [:])
        }
    }
    private func guestKey() async throws -> String {
        let r = await call("/apps/demo-app/_host/guest", api(), method: "POST", body: #"{"action":"new"}"#, owner: true)
        XCTAssertEqual(r.0, 200)
        let link = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(r.1.utf8)) as? [String: Any])?["link"] as? String)
        XCTAssertTrue(link.hasPrefix("https://my.neo.qili2.com/apps/demo-app/guest/#key="))
        return String(link.split(separator: "=").last!)
    }

    func testPagesNeedTheRightPersonAndARealNavigation() async {
        var r = await call("/apps/demo-app/", nav); XCTAssertEqual(r.0, 303)
        XCTAssertEqual(r.2["Location"], NeoPersonalBrowser.loginLocation("/apps/demo-app/"))
        r = await call("/apps/demo-app/", nav, owner: true); XCTAssertEqual(r.1, "demo-app-owner")
        XCTAssertNotNil(r.2["Content-Security-Policy"])
        r = await call("/apps/demo-app/", api(), owner: true); XCTAssertEqual(r.0, 403)
        r = await call("/apps/demo-app/app.mjs", ["sec-fetch-site": "same-origin", "sec-fetch-dest": "script"]); XCTAssertEqual(r.0, 401)
        r = await call("/apps/demo-app/guest/", nav); XCTAssertEqual(r.1, "demo-app-guest")
        r = await call("/apps/solo-app/guest/", nav); XCTAssertEqual(r.0, 404)
        r = await call("/apps/missing/", nav, owner: true); XCTAssertEqual(r.0, 404)
        r = await call("/apps/demo-app", nav); XCTAssertEqual(r.2["Location"], "/apps/demo-app/")
        for path in ["/apps/demo-app/../solo-app/", "/apps/demo-app/.env", "/apps/demo-app//app.mjs", "/apps/demo-app/%2e%2e/x", "/apps/Demo/", "/apps/demo-app/mini-app.json"] {
            r = await call(path, nav, owner: true); XCTAssertEqual(r.0, 404, path)
        }
        XCTAssertEqual(NeoMiniAppHost.loginTarget("/apps/demo-app/", home: home), "/apps/demo-app/")
        for bad in ["/apps/missing/", "/apps/demo-app/guest/", "//evil.example/", "/apps/demo-app/x"] { XCTAssertNil(NeoMiniAppHost.loginTarget(bad, home: home), bad) }
        XCTAssertFalse(NeoMiniAppHost.owns("/apps/"))
    }

    func testOwnerAndGuestStayApart() async throws {
        let server = try await FakeServer(); try connect(server.port); try connect(server.port, id: "solo-app")
        let key = try await guestKey(), asGuest = api(["cookie": "__Secure-NeoAppGuest-demo-app=\(key)"])
        var r = await call("/apps/demo-app/guest/_host/enter", api(), method: "POST", body: #"{"key":"\#(key)"}"#); XCTAssertEqual(r.0, 200)
        XCTAssertEqual(r.2["Set-Cookie"], "__Secure-NeoAppGuest-demo-app=\(key); Path=/apps/demo-app/guest/; Max-Age=31536000; Secure; HttpOnly; SameSite=Strict")
        r = await call("/apps/demo-app/guest/_host/enter", api(), method: "POST", body: #"{"key":"\#(String(repeating: "0", count: 64))"}"#); XCTAssertEqual(r.0, 401)
        r = await call("/apps/demo-app/guest/api/status", asGuest); XCTAssertEqual(r.0, 200)
        for path in ["/apps/demo-app/api/status", "/apps/demo-app/_host/guest", "/apps/solo-app/api/status"] { r = await call(path, asGuest); XCTAssertEqual(r.0, 401, path) }
        r = await call("/apps/solo-app/guest/api/status", api(["cookie": "__Secure-NeoAppGuest-solo-app=\(key)"])); XCTAssertEqual(r.0, 404)
        r = await call("/apps/demo-app/guest/api/status", api(), owner: true); XCTAssertEqual(r.0, 401)
        let file = home.appendingPathComponent("data/mini-apps/demo-app/guest.json")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(key))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let next = try await guestKey(); XCTAssertNotEqual(next, key)
        r = await call("/apps/demo-app/guest/api/status", asGuest); XCTAssertEqual(r.0, 401)
        r = await call("/apps/demo-app/_host/guest", api(), method: "POST", body: #"{"action":"revoke"}"#, owner: true); XCTAssertEqual(r.1, #"{"active":false}"#)
        r = await call("/apps/demo-app/guest/api/status", api(["cookie": "__Secure-NeoAppGuest-demo-app=\(next)"])); XCTAssertEqual(r.0, 401)
    }

    func testTheAppServerSeesNoCookieAndSetsNoHeaders() async throws {
        let server = try await FakeServer(); try connect(server.port)
        var r = await call("/apps/demo-app/api/command", api(["cookie": "__Host-NeoPersonal=secret", "x-app-note": "hello", "authorization": "Bearer mine"]), method: "POST", body: "{}", owner: true)
        XCTAssertEqual(r.0, 200); XCTAssertEqual(r.2["type"], "application/json; charset=utf-8"); XCTAssertNil(r.2["Set-Cookie"])
        let seen = try XCTUnwrap(server.requests.first).lowercased()
        XCTAssertTrue(seen.hasPrefix("post /owner/api/command")); XCTAssertTrue(seen.contains("x-app-note: hello")); XCTAssertTrue(seen.contains("authorization: bearer run-token"))
        XCTAssertFalse(seen.contains("cookie")); XCTAssertFalse(seen.contains("bearer mine"))
        server.answer = "HTTP/1.1 200 OK\r\nX-Neo-File: media/a.png\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        r = await call("/apps/demo-app/media/x", ["sec-fetch-site": "same-origin", "sec-fetch-dest": "image"], owner: true); XCTAssertEqual(r.0, 299); XCTAssertEqual(r.1, "media/a.png")
        for headers in [api(["sec-fetch-site": "cross-site"]), api(["x-neo-app": ""]), api(["origin": "https://evil.example"])] {
            r = await call("/apps/demo-app/api/command", headers, method: "POST", body: "{}", owner: true); XCTAssertEqual(r.0, 403)
        }
        XCTAssertEqual(server.requests.count, 2)
    }

    func testAStoppedServerIsStartedOnceByTheHarness() async throws {
        let server = try await FakeServer(), home = home!, digest = digest, port = server.port
        var r = await call("/apps/demo-app/api/status", api(), owner: true, start: { id in
            try? Data(#"{"port":\#(port),"token":"t","digest":"\#(digest)"}"#.utf8).write(to: home.appendingPathComponent("data/mini-apps/\(id)/run.json")); return true
        })
        XCTAssertEqual(r.0, 200)
        try FileManager.default.removeItem(at: home.appendingPathComponent("data/mini-apps/demo-app/run.json"))
        r = await call("/apps/demo-app/api/status", api(), owner: true); XCTAssertEqual(r.0, 502)
    }

    func testHomeCollectsCardsFromManifestsInOrder() throws {
        let apps = home.appendingPathComponent("harness-apps")
        func folder(_ name: String, _ json: String) throws {
            let at = apps.appendingPathComponent(name); try FileManager.default.createDirectory(at: at, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: at.appendingPathComponent("mini-app.json"))
        }
        func entry(_ id: String, _ order: Int, _ opens: String) -> String {
            #"{"schema":1,"id":"\#(id)","title":"T-\#(id)","detail":"d","mark":"D","color":"ink","order":\#(order),"opens":"\#(opens)"}"#
        }
        try folder("late-page", entry("late-page", 300, "/late/")); try folder("first-page", entry("first-page", 1, "/dots"))
        try folder("demo-app", entry("demo-app", 2, "/stale/")); try folder("outside", entry("outside", 3, "//evil.example/"))
        try folder("wrong-name", entry("other", 4, "/other/")); try folder("broken", "{")
        try folder("waiting", #"{"schema":1,"id":"waiting","title":"W","detail":"d","mark":"W","color":"ink"}"#)
        XCTAssertEqual(NeoMiniApp.cards(home: home, harnessApps: apps).map(\.path), ["/dots", "/apps/demo-app/", "/apps/solo-app/", "/late/"])
        func html(_ harness: URL?, _ root: URL) -> String {
            let page = NeoMiniAppsPage.page("/apps/", method: "GET", headers: nav, enabled: true, home: root, harnessApps: harness) { _ in .init(capability: "c", dashboardCSRF: "d", cookie: "x") }
            return String(decoding: page.body ?? Data(), as: UTF8.self)
        }
        let full = html(apps, home)
        XCTAssertTrue(full.contains(#"href="/dots""#)); XCTAssertTrue(full.contains("&lt;b&gt;demo-app")); XCTAssertFalse(full.contains("<b>demo")); XCTAssertFalse(full.contains("evil"))
        XCTAssertTrue(html(nil, home.appendingPathComponent("empty")).contains("还没有找到小程序"))
    }

    func testSizesAreBoundedBeforeABodyIsRead() {
        XCTAssertEqual(NeoMiniAppHost.maxBytes("/apps/demo-app/guest/api/upload"), NeoMiniAppHost.maxUpload)
        XCTAssertEqual(NeoMiniAppHost.maxBytes("/apps/demo-app/guest/_host/enter"), 4_096)
        XCTAssertEqual(NeoMiniAppHost.maxBytes("/apps/demo-app/"), 0); XCTAssertNil(NeoMiniAppHost.maxBytes("/digital-human/"))
    }

    /// Rewrites an app's manifest as a Harness update would.
    private func manifest(_ id: String, _ extra: String) throws {
        try Data(#"{"schema":1,"id":"\#(id)","title":"t","detail":"d","mark":"D","color":"mint","server":"server/main.mjs",\#(extra)}"#.utf8)
            .write(to: home.appendingPathComponent("versions/mini-apps/\(id)/\(digest)/mini-app.json"))
    }

    func testPermissionsAreClosedUntilTheManifestListsThem() async throws {
        var r = await call("/apps/solo-app/", nav, owner: true)
        XCTAssertTrue(r.2["Permissions-Policy"]!.contains("camera=()")); XCTAssertFalse(r.2["Content-Security-Policy"]!.contains("wasm"))
        try manifest("solo-app", #""allows":["camera","wasm"]"#)
        r = await call("/apps/solo-app/", nav, owner: true)
        XCTAssertTrue(r.2["Permissions-Policy"]!.contains("camera=(self)")); XCTAssertTrue(r.2["Content-Security-Policy"]!.contains("'wasm-unsafe-eval'"))
    }

    func testFilesOutsideTheAppFolderNeedAPermission() throws {
        let file = home.appendingPathComponent("自拍 1.mov"); try Data("v".utf8).write(to: file)
        let encoded = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        XCTAssertNil(NeoMiniAppHost.file(try XCTUnwrap(NeoMiniApp.load("solo-app", home: home)), encoded))
        try manifest("solo-app", #""allows":["files"]"#)
        let app = try XCTUnwrap(NeoMiniApp.load("solo-app", home: home))
        XCTAssertEqual(NeoMiniAppHost.file(app, encoded)?.path, "自拍 1.mov")
        XCTAssertEqual(NeoMiniAppHost.file(app, "media/a.mp4")?.root, app.files)
        XCTAssertNil(NeoMiniAppHost.file(app, home.path + "/.hidden"))
        XCTAssertEqual(NeoMiniAppHost.mime("a.MOV"), "video/mp4"); XCTAssertEqual(NeoMiniAppHost.mime("a.glb"), "model/gltf-binary")
    }

    func testAFormerAddressLeadsToTheInstalledApp() throws {
        try manifest("solo-app", #""was":"/old-place/""#)
        XCTAssertEqual(NeoMiniApp.moved(from: "/old-place", home: home)?.entry, "/apps/solo-app/")
        XCTAssertEqual(NeoMiniApp.moved(from: "/old-place/", home: home)?.entry, "/apps/solo-app/")
        for path in ["/", "/old-place/app.mjs", "/other/", "/apps/old-place/"] { XCTAssertNil(NeoMiniApp.moved(from: path, home: home), path) }
    }

    func testNativeAbilitiesNeedTheAppsTokenAndManifest() async throws {
        try connect(9, id: "solo-app")
        func ask(_ path: String, _ token: String? = "run-token") async -> Int {
            await NeoMiniAppNative.respond("/_neo/native/" + path, token: token, body: Data("{}".utf8), home: home).status
        }
        var status = await ask("solo-app/desktop-sprite/none"); XCTAssertEqual(status, 403)
        try manifest("solo-app", #""native":["desktop-sprite"]"#)
        for token in [nil, "", "other"] { status = await ask("solo-app/desktop-sprite/none", token); XCTAssertEqual(status, 401) }
        status = await ask("demo-app/desktop-sprite/none"); XCTAssertEqual(status, 401)
        status = await ask("solo-app/paired-node/invoke"); XCTAssertEqual(status, 403)
        status = await ask("solo-app/desktop-sprite/none"); XCTAssertEqual(status, 422)
    }

    @MainActor
    func testDesktopSpriteTakesOnlyTheNamedModelFile() async throws {
        let files = home.appendingPathComponent("files"), sha = String(repeating: "b", count: 64)
        try FileManager.default.createDirectory(at: files.appendingPathComponent("models"), withIntermediateDirectories: true)
        try Data("not a model".utf8).write(to: files.appendingPathComponent("models/\(sha).glb"))
        let store = NeoSpriteAppearanceStore(root: home.appendingPathComponent("sprite"))
        for file in ["models/\(sha).glb", "../models/\(sha).glb", "/etc/hosts"] {
            let body: [String: Any] = ["expectedRevision": 0, "requestId": UUID().uuidString, "commitment": "c", "sha256": sha, "file": file, "vertices": 1, "triangles": 1]
            let r = await NeoMiniAppNative.desktopSprite("apply", try JSONSerialization.data(withJSONObject: body), files: files, store: store)
            XCTAssertEqual(r.status, 422, file)
        }
        XCTAssertEqual(store.snapshot().revision, 0)
    }
}
