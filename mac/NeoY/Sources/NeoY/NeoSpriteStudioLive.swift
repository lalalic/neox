import Foundation

/// Owner-only camera prototype. The gateway serves immutable static bytes; it
/// never watches, accepts, or forwards camera frames.
enum NeoSpriteStudioLive {
    static let entry = "/sprite-studio/live/"
    static let alias = "/sprite-studio/live"
    static var root: URL {
        NeoYPaths.supportDirectory.appendingPathComponent("sprite-studio-live-web", isDirectory: true)
    }

    private struct Asset {
        let type: String
        let destination: String
        let limit: Int
        init(_ type: String, _ destination: String, _ limit: Int = 160_000) {
            self.type = type
            self.destination = destination
            self.limit = limit
        }
    }
    private static let js = "text/javascript; charset=utf-8"
    private static let assets: [String: Asset] = [
        "index.html": Asset("text/html; charset=utf-8", "document"),
        "studio.css": Asset("text/css; charset=utf-8", "style"),
        "app.mjs": Asset(js, "script"),
        "avatar.mjs": Asset(js, "script"),
        "tracking.mjs": Asset(js, "script"),
        "three.mjs": Asset(js, "script", 900_000),
        "vision.mjs": Asset(js, "script", 300_000),
        "vision_wasm_internal.js": Asset(js, "script", 500_000),
        "vision_wasm_nosimd_internal.js": Asset(js, "script", 500_000),
        "vision_wasm_internal.wasm": Asset("application/wasm", "empty", 16_000_000),
        "vision_wasm_nosimd_internal.wasm": Asset("application/wasm", "empty", 16_000_000),
        "face.task": Asset("application/octet-stream", "empty", 5_000_000)
    ]
    private static let security: [String: String] = {
        let origin = NeoPersonalBrowser.origin + entry
        let fetches = assets.keys.filter { assets[$0]?.destination == "empty" }.sorted().map { origin + $0 }.joined(separator: " ")
        return [
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'none'; script-src \(origin) 'wasm-unsafe-eval'; style-src \(origin); connect-src \(fetches); img-src data:; media-src blob:; object-src 'none'; worker-src 'none'; frame-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'",
            "Permissions-Policy": "camera=(self), microphone=(), geolocation=()",
            "Referrer-Policy": "no-referrer",
            "X-Content-Type-Options": "nosniff",
            "Cross-Origin-Resource-Policy": "same-origin",
            "Cross-Origin-Opener-Policy": "same-origin",
            "X-Frame-Options": "DENY"
        ]
    }()
    struct Reply {
        let status: Int
        var body: Data? = nil
        var type: String = "text/plain; charset=utf-8"
        var headers: [String: String] = security
    }

    static func owns(_ path: String) -> Bool { path == alias || path.hasPrefix(entry) }

    static func reply(method: String, path: String, target: String, headers: [String: String],
                      enabled: Bool, root: URL, authenticate: (Bool) -> NeoPersonalBrowser.Proof?) -> Reply {
        guard enabled, path == target, owns(path) else { return Reply(status: 404) }
        let document = path == alias || path == entry
        let name = document ? "index.html" : String(path.dropFirst(entry.count))
        guard let asset = assets[name], document || asset.destination != "document" else { return Reply(status: 404) }
        guard method == "GET" || method == "HEAD" else {
            return Reply(status: 405, headers: security.merging(["Allow":"GET, HEAD"]) { _, new in new })
        }
        guard headers["service-worker"] == nil,
              document ? NeoPersonalBrowser.navigation(headers) :
                headers["sec-fetch-site"] == "same-origin" && headers["sec-fetch-dest"] == asset.destination
        else { return Reply(status: 403) }
        guard let proof = authenticate(document && method == "GET") else {
            if document && method == "GET" {
                return Reply(status: 303, headers: security.merging(
                    ["Location": NeoPersonalBrowser.loginLocation(entry)]) { _, new in new })
            }
            return Reply(status: 401)
        }
        if path == alias {
            return Reply(status: 302, headers: security.merging(["Location":entry]) { _, new in new })
        }
        let parts = name.split(separator: ".", maxSplits: 1)
        guard parts.count == 2,
              let body = try? NeoSpriteStudioRelease.asset(String(parts[0]), String(parts[1]),
                    limit: asset.limit, root: root, bundled: { nil }) else { return Reply(status: 503) }
        var out = security
        if document { out["Set-Cookie"] = proof.cookie }
        if method == "HEAD" {
            out["Content-Length"] = String(body.count)
            out["Content-Type"] = asset.type
        }
        return Reply(status: 200, body: method == "HEAD" ? nil : body, type: asset.type, headers: out)
    }
}
