import Foundation

/// The one public route for every Harness mini app:
/// `/apps/<id>/` for the owner and, when the app allows it,
/// `/apps/<id>/guest/` for one person with a private link.
///
/// The host decides who is asking and checks every request. Pages come from
/// the package's `web/owner` and `web/guest`. `api/` and `media/` go to the
/// app's loopback server, which never sees a cookie and cannot set headers.
/// A guest's cookie is limited to that app's guest path and is no Neo session.
struct NeoMiniAppHost: Sendable {
    enum Area: String { case owner, guest }
    enum Outcome { case reply(NeoMiniAppHost.Reply), file(root: URL, path: String) }
    struct Reply {
        let status: Int
        var body: Data? = nil
        var contentType = "text/plain; charset=utf-8"
        var headers = NeoMiniAppHost.security
    }
    struct Target { let id: String; let area: Area; let rest: String }
    typealias Start = @Sendable (_ id: String) async -> Bool

    static let prefix = "/apps/"
    static let maxUpload = 4 * 1024 * 1024
    static let security = headers(for: [])
    /// Everything is closed unless the app's manifest lists it in `allows`.
    static func headers(for allows: Set<String>) -> [String: String] {
        let script = allows.contains("wasm") ? "'self' 'wasm-unsafe-eval'" : "'self'"
        return [
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'none'; script-src \(script); style-src 'self'; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; worker-src 'none'; object-src 'none'",
            "Permissions-Policy": "camera=\(allows.contains("camera") ? "(self)" : "()"), microphone=(), geolocation=()",
            "Referrer-Policy": "no-referrer", "X-Content-Type-Options": "nosniff", "X-Frame-Options": "DENY",
            "Cross-Origin-Resource-Policy": "same-origin", "Cross-Origin-Opener-Policy": "same-origin",
        ]
    }
    /// Chrome does not play video/quicktime; H.264 in a MOV plays as MP4.
    static func mime(_ file: String) -> String? {
        ["mov": "video/mp4", "m4v": "video/mp4", "glb": "model/gltf-binary", "webp": "image/webp"][(file as NSString).pathExtension.lowercased()]
    }
    private static let types = [
        "html": ("text/html; charset=utf-8", "document"), "mjs": ("text/javascript; charset=utf-8", "script"),
        "js": ("text/javascript; charset=utf-8", "script"), "css": ("text/css; charset=utf-8", "style"),
        "svg": ("image/svg+xml", "image"), "png": ("image/png", "image"), "jpg": ("image/jpeg", "image"),
        "webp": ("image/webp", "image"), "woff2": ("font/woff2", "font"),
        // Fetched by a page's own library, such as face tracking.
        "wasm": ("application/wasm", "empty"), "task": ("application/octet-stream", "empty"),
    ]
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil
        c.connectionProxyDictionary = [:]; c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c)
    }()

    let home: URL
    var start: Start = NeoMiniAppHost.startWithHarness

    static func owns(_ path: String) -> Bool { path.hasPrefix(prefix) && path != prefix }
    /// Plain ASCII names only, so nothing needs decoding or can leave the folder.
    static func target(_ path: String) -> Target? {
        guard owns(path), path.range(of: "^[A-Za-z0-9/._-]+$", options: .regularExpression) != nil else { return nil }
        var parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let id = parts.removeFirst()
        guard NeoMiniApp.validID(id), !parts.isEmpty else { return nil }
        let guest = parts.count > 1 && parts[0] == "guest"
        if guest { parts.removeFirst() }
        guard parts.dropLast().allSatisfy({ !$0.isEmpty }), parts.allSatisfy({ !$0.hasPrefix(".") }) else { return nil }
        return Target(id: id, area: guest ? .guest : .owner, rest: parts.joined(separator: "/"))
    }
    /// Checked before a body is read, so an unsigned request cannot send much.
    static func maxBytes(_ path: String) -> Int? {
        guard owns(path) else { return nil }
        guard let rest = target(path)?.rest else { return 0 }
        return rest.hasPrefix("api/") ? maxUpload : rest.hasPrefix("_host/") ? 4_096 : 0
    }
    static func json(_ object: [String: Any], _ status: Int = 200) -> Reply {
        Reply(status: status, body: try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              contentType: "application/json; charset=utf-8")
    }
    private static func redirect(_ location: String, _ status: Int) -> Reply {
        Reply(status: status, headers: security.merging(["Location": location]) { _, new in new })
    }
    /// Where to return after sign-in, only for an app that is installed.
    static func loginTarget(_ value: String?, home: URL) -> String? {
        guard let value, let t = target(value.hasSuffix("/") ? value : value + "/"), t.area == .owner, t.rest.isEmpty else { return nil }
        return NeoMiniApp.load(t.id, home: home)?.entry
    }

    // MARK: requests

    func respond(method: String, path: String, headers: [String: String], body: Data?,
                 owner: @escaping @Sendable (Bool) -> NeoPersonalBrowser.Proof?) async -> Outcome {
        if !path.dropFirst(Self.prefix.count).contains("/"), method == "GET", NeoPersonalBrowser.navigation(headers),
           Self.target(path + "/") != nil { return .reply(Self.redirect(path + "/", 302)) }
        guard headers["service-worker"] == nil else { return .reply(Reply(status: 403)) }
        guard let t = Self.target(path), let app = NeoMiniApp.load(t.id, home: home),
              t.area == .owner || app.allowsGuest else { return .reply(Reply(status: 404)) }
        // Two separate identities: neither cookie opens the other's side.
        let known = { t.area == .owner ? owner(false) != nil : app.isGuest(Self.cookie(app.guestCookie, headers)) }

        guard t.rest.hasPrefix("api/") || t.rest.hasPrefix("media/") || t.rest.hasPrefix("_host/") else {
            return .reply(page(app, t, method: method, headers: headers, owner: owner))
        }
        if let status = Self.rejection(t.rest, method: method, headers: headers) { return .reply(Reply(status: status)) }
        if t.rest.hasPrefix("_host/") { return .reply(hostCommand(app, t, method: method, body: body, known: known)) }
        guard known() else { return .reply(Reply(status: 401)) }
        return await forward(app, t, method: method, headers: headers, body: body)
    }

    private static func cookie(_ name: String, _ headers: [String: String]) -> String? {
        let found = (headers["cookie"] ?? "").split(separator: ";").compactMap { part -> String? in
            let pair = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            return pair.count == 2 && pair[0] == name ? String(pair[1]) : nil
        }
        return found.count == 1 ? found[0] : nil
    }

    /// The page's own script must be asking, not another site or a typed address.
    static func rejection(_ rest: String, method: String, headers: [String: String]) -> Int? {
        let media = rest.hasPrefix("media/")
        guard method == "GET" || (method == "POST" && !media) else { return 405 }
        guard headers["sec-fetch-site"] == "same-origin" else { return 403 }
        if media, ["image", "video", "audio"].contains(headers["sec-fetch-dest"] ?? "") { return nil }
        guard headers["x-neo-app"] == "1" else { return 403 }
        return method == "GET" || headers["origin"] == NeoPersonalBrowser.origin ? nil : 403
    }

    private func page(_ app: NeoMiniApp, _ t: Target, method: String, headers: [String: String],
                      owner: (Bool) -> NeoPersonalBrowser.Proof?) -> Reply {
        let name = t.rest.isEmpty ? "index.html" : t.rest
        guard method == "GET" else { return Reply(status: 405) }
        guard let (mime, destination) = Self.types[(name as NSString).pathExtension] else { return Reply(status: 404) }
        let document = destination == "document"
        guard document ? NeoPersonalBrowser.navigation(headers)
                : headers["sec-fetch-site"] == "same-origin" && headers["sec-fetch-dest"] == destination else { return Reply(status: 403) }
        var out = Self.headers(for: app.allows)
        if t.area == .owner {
            guard let proof = owner(document) else {
                return document ? Self.redirect(NeoPersonalBrowser.loginLocation(app.entry), 303) : Reply(status: 401)
            }
            if document, let cookie = proof.cookie { out["Set-Cookie"] = cookie }
        }
        // Guest pages are a shell without data, so they open before the key is checked.
        let root = app.web.appendingPathComponent(t.area.rawValue, isDirectory: true).resolvingSymlinksInPath()
        let file = root.appendingPathComponent(name).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file) else { return Reply(status: 404) }
        return Reply(status: 200, body: data, contentType: mime, headers: out)
    }

    /// Guest links belong to the host so that no app handles keys or cookies.
    private func hostCommand(_ app: NeoMiniApp, _ t: Target, method: String, body: Data?, known: () -> Bool) -> Reply {
        let object = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        switch (t.area, t.rest, method) {
        case (.guest, "_host/enter", "POST"):
            guard let key = object["key"] as? String, app.isGuest(key) else { return Reply(status: 401) }
            var reply = Self.json(["ok": true])
            reply.headers["Set-Cookie"] = "\(app.guestCookie)=\(key); Path=\(app.guestEntry); Max-Age=31536000; Secure; HttpOnly; SameSite=Strict"
            return reply
        case (.owner, "_host/guest", _):
            guard known() else { return Reply(status: 401) }
            guard app.allowsGuest else { return Reply(status: 404) }
            do {
                switch (method, object["action"] as? String) {
                case ("GET", _): return Self.json(["active": app.guestIsOpen])
                case (_, "new"): return Self.json(["active": true, "link": NeoPersonalBrowser.origin + app.guestEntry + "#key=" + (try app.newGuestKey())])
                case (_, "revoke"): try app.closeGuest(); return Self.json(["active": false])
                default: return Self.json(["error": "action must be new or revoke"], 422)
                }
            } catch { return Self.json(["error": error.localizedDescription], 500) }
        default: return Reply(status: 404)
        }
    }

    // MARK: the app's server

    private func forward(_ app: NeoMiniApp, _ t: Target, method: String, headers: [String: String], body: Data?) async -> Outcome {
        guard app.hasServer else { return .reply(Reply(status: 404)) }
        var answer = await send(app, t, method: method, headers: headers, body: body)
        // Nothing listened, so nothing was received: safe to start it and ask once more.
        if case .notRunning = answer, await start(app.id) { answer = await send(app, t, method: method, headers: headers, body: body) }
        guard case .answered(let data, let response) = answer else {
            return .reply(Self.json(["error": "小程序的服务暂时没有回应"], 502))
        }
        if response.statusCode == 200, let file = response.value(forHTTPHeaderField: "x-neo-file") {
            return Self.file(app, file).map { .file(root: $0.root, path: $0.path) } ?? .reply(Reply(status: 404))
        }
        guard (200..<500).contains(response.statusCode) || response.statusCode == 503, data.count <= 8 * 1024 * 1024 else {
            return .reply(Self.json(["error": "小程序的服务出错了"], 502))
        }
        // Always JSON and always the host's headers, whatever the app answers.
        return .reply(Reply(status: response.statusCode, body: data, contentType: "application/json; charset=utf-8"))
    }
    /// A file in the app's own folder, or anywhere when its manifest allows `files`.
    static func file(_ app: NeoMiniApp, _ encoded: String) -> (root: URL, path: String)? {
        guard let path = encoded.removingPercentEncoding, !path.isEmpty else { return nil }
        guard path.hasPrefix("/") else { return (app.files, path) }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard app.allows.contains("files"), !url.lastPathComponent.hasPrefix(".") else { return nil }
        return (url.deletingLastPathComponent(), url.lastPathComponent)
    }
    private enum Answer { case answered(Data, HTTPURLResponse), notRunning, failed }
    private func send(_ app: NeoMiniApp, _ t: Target, method: String, headers: [String: String], body: Data?) async -> Answer {
        guard let run = app.run(), let url = URL(string: "http://127.0.0.1:\(run.port)/\(t.area.rawValue)/\(t.rest)") else { return .notRunning }
        var request = URLRequest(url: url)
        request.httpMethod = method; request.httpBody = body
        for (key, value) in headers where key == "content-type" || (key.hasPrefix("x-app-") && value.utf8.count <= 200) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("Bearer " + run.token, forHTTPHeaderField: "authorization")
        do {
            let (data, response) = try await Self.session.data(for: request)
            return (response as? HTTPURLResponse).map { .answered(data, $0) } ?? .failed
        } catch let error as URLError where error.code == .cannotConnectToHost { return .notRunning } catch { return .failed }
    }

    /// `neo app start` waits until the server answers, and does nothing when it already does.
    static let startWithHarness: Start = { id in
        guard NeoMiniApp.validID(id), let cli = NeoCLISetup.cliPath() else { return false }
        return await withCheckedContinuation { done in
            let process = Process()
            process.executableURL = cli
            process.arguments = ["app", "start", id, "--apply"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            process.environment = env
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch { process.terminationHandler = nil; done.resume(returning: false) }
        }
    }
}
