import Foundation

/// Exact owner-browser assets for the Sprite Studio. The browser handles
/// capture and rendering. No camera media, credentials or writes reach NeoY.
enum NeoSpriteStudioWeb {
    static let entry = "/sprite-studio/"
    static let entryWithoutSlash = "/sprite-studio"
    private struct Asset {
        let name: String
        let ext: String
        let mime: String
        let destination: String
    }
    private static let assets: [String: Asset] = [
        entry: Asset(name: "SpriteStudio", ext: "html", mime: "text/html; charset=utf-8", destination: "document"),
        entry + "style.css": Asset(name: "SpriteStudioStyle", ext: "css", mime: "text/css; charset=utf-8", destination: "style"),
        entry + "studio.mjs": Asset(name: "SpriteStudioApp", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
        entry + "cartoon.mjs": Asset(name: "SpriteStudioCartoon", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script")
    ]
    private static let security: [String: String] = [
        "Cache-Control": "no-store",
        "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src blob: data:; media-src blob:; connect-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; worker-src 'none'",
        "Permissions-Policy": "camera=(self), microphone=(), geolocation=()",
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff",
        "Cross-Origin-Resource-Policy": "same-origin",
        "Cross-Origin-Opener-Policy": "same-origin",
        "X-Frame-Options": "DENY"
    ]
    struct Reply {
        let status: Int
        var body: Data? = nil
        var contentType: String = "text/plain; charset=utf-8"
        var headers: [String: String] = security
    }

    static func owns(_ path: String) -> Bool {
        path == entryWithoutSlash || path.hasPrefix(entry)
    }

    static func reply(method: String, path: String, headers: [String: String],
                      enabled: Bool, authenticate: (Bool) -> NeoPersonalBrowser.Proof?) -> Reply {
        let alias = path == entryWithoutSlash
        guard enabled, let asset = assets[alias ? entry : path] else { return Reply(status: 404) }
        guard method == "GET" || method == "HEAD" else {
            return Reply(status: 405, headers: security.merging(["Allow": "GET, HEAD"]) { _, new in new })
        }
        let document = asset.destination == "document"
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
        if alias {
            return Reply(status: 302, headers: security.merging(["Location": entry]) { _, new in new })
        }
        guard let url = Bundle.main.url(forResource: asset.name, withExtension: asset.ext),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count <= 400_000
        else { return Reply(status: 503) }
        var responseHeaders = security
        if document { responseHeaders["Set-Cookie"] = proof.cookie }
        if method == "HEAD" {
            responseHeaders["Content-Length"] = String(data.count)
            responseHeaders["Content-Type"] = asset.mime
        }
        return Reply(status: 200, body: method == "HEAD" ? nil : data,
                     contentType: asset.mime, headers: responseHeaders)
    }
}
