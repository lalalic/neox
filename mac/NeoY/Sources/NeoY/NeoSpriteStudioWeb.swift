import Foundation

/// Exact owner-browser assets for the Sprite Studio. The browser handles
/// capture and rendering. An explicit action can send one still to local Vision.
enum NeoSpriteStudioWeb {
    static let entry = "/sprite-studio/"
    static let entryWithoutSlash = "/sprite-studio"
    static let cutout = entry + "api/cutout"
    static let faceFit = entry + "api/face-fit"

    private static let expectedIntent = [cutout: "cutout-v1", faceFit: "face-fit-v1"]
    static func processesStill(_ path: String) -> Bool { expectedIntent[path] != nil }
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
        entry + "gnm.mjs": Asset(name: "SpriteStudioGNM", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
        entry + "cartoon.mjs": Asset(name: "SpriteStudioCartoon", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
        entry + "chibi.mjs": Asset(name: "SpriteStudioChibi", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
        entry + "chibi-sample.mjs": Asset(name: "SpriteStudioChibiSample", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script")
    ]
    private static let conceptSources = NeoSpriteStudioConcepts.Action.allCases
        .map { NeoPersonalBrowser.origin + $0.endpoint }.joined(separator: " ")
    private static let gnmSources = NeoSpriteStudioGNM.Action.allCases
        .map { NeoPersonalBrowser.origin + $0.endpoint }.joined(separator: " ")
    private static let appearanceSources = NeoSpriteStudioAppearance.Action.allCases
        .map { NeoPersonalBrowser.origin + $0.endpoint }.joined(separator: " ")
    private static let security: [String: String] = [
        "Cache-Control": "no-store",
        "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src blob: data:; media-src blob:; connect-src \(NeoPersonalBrowser.origin)\(cutout) \(NeoPersonalBrowser.origin)\(faceFit) \(conceptSources) \(gnmSources) \(appearanceSources); base-uri 'none'; frame-ancestors 'none'; form-action 'none'; worker-src 'none'",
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

    static func stillRejection(method: String, target: String, headers: [String: String],
                               body: Data?, enabled: Bool, authenticate: () -> Bool) -> Reply? {
        guard enabled, let intent = expectedIntent[target] else { return Reply(status: 404) }
        guard method == "POST" else {
            return Reply(status: 405, headers: security.merging(["Allow": "POST"]) { _, new in new })
        }
        guard headers["origin"] == NeoPersonalBrowser.origin,
              headers["sec-fetch-site"] == "same-origin",
              headers["x-neo-sprite-processing"] == intent,
              headers["service-worker"] == nil else { return Reply(status: 403) }
        guard authenticate() else { return Reply(status: 401) }
        guard headers["content-type"]?.lowercased() == "image/png" else { return Reply(status: 415) }
        guard let body, !body.isEmpty else { return Reply(status: 400) }
        guard body.count <= NeoSpriteStill.maxBytes else { return Reply(status: 413) }
        return nil
    }

    static func removeBackground(_ data: Data) -> Reply {
        do {
            return Reply(status: 200, body: try NeoSpriteForeground.shared.png(data), contentType: "image/png")
        } catch NeoSpriteForeground.Failure.invalid {
            return Reply(status: 400)
        } catch NeoSpriteForeground.Failure.noSubject {
            return Reply(status: 422)
        } catch {
            return Reply(status: 503)
        }
    }

    static func fitFace(_ data: Data) async -> Reply {
        do {
            let profile = try NeoSpriteFaceFitter.shared.fit(data)
            // Image pixels and raw landmarks never enter the render boundary.
            let body = try await NeoSpriteChibiWire.data(profile)
            return Reply(status: 200, body: body, contentType: "application/json; charset=utf-8")
        } catch NeoSpriteFaceFitter.Failure.invalid {
            return Reply(status: 400)
        } catch NeoSpriteFaceFitter.Failure.noFrontalFace {
            return Reply(status: 422)
        } catch {
            return Reply(status: 503)
        }
    }

    static func reply(method: String, path: String, headers: [String: String],
                      enabled: Bool, releaseRoot: URL = NeoSpriteStudioRelease.root,
                      authenticate: (Bool) -> NeoPersonalBrowser.Proof?) -> Reply {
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
        guard let data = try? NeoSpriteStudioRelease.asset(asset.name, asset.ext, limit: 400_000, root: releaseRoot, bundled: {
            Bundle.main.url(forResource: asset.name, withExtension: asset.ext)
        }) else { return Reply(status: 503) }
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
