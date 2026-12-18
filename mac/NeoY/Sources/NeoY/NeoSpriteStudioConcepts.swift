import Foundation

/// Exact Studio browser operations; the Dots adapter owns the job and files.
/// Never promote a browser session to the owner machine API or forward cookies.
enum NeoSpriteStudioConcepts {
    enum Action: String, CaseIterable {
        case generate, status, approve, cancel

        var endpoint: String {
            let base = NeoSpriteStudioWeb.entry + "api/concepts"
            return self == .generate ? base : base + "/" + rawValue
        }
        var intent: String { "openai-concept-\(rawValue)-v1" }
        var maxBytes: Int { self == .generate ? NeoSpriteStill.maxBytes : 2048 }
    }
    enum Failure: Error { case malformed }

    static func action(_ path: String) -> Action? {
        Action.allCases.first { $0.endpoint == path }
    }

    static func rejection(_ action: Action, method: String, target: String, headers: [String: String],
                          body: Data?, enabled: Bool, authenticate: () -> Bool) -> NeoSpriteStudioWeb.Reply? {
        func reply(_ code: Int) -> NeoSpriteStudioWeb.Reply { .init(status: code) }
        guard enabled, target == action.endpoint else { return reply(404) }
        guard method == "POST" else {
            var out = reply(405)
            out.headers["Allow"] = "POST"
            return out
        }
        guard headers["origin"] == NeoPersonalBrowser.origin,
              headers["sec-fetch-site"] == "same-origin",
              headers["x-neo-sprite-processing"] == action.intent,
              headers["service-worker"] == nil else { return reply(403) }
        guard authenticate() else { return reply(401) }
        let expected = action == .generate ? "image/png" : "application/json"
        guard headers["content-type"]?.lowercased() == expected else { return reply(415) }
        guard let body, !body.isEmpty else { return reply(400) }
        guard body.count <= action.maxBytes else { return reply(413) }
        return nil
    }

    static func command(_ action: Action, body: Data) throws -> Data {
        var fields: [String: String] = ["action": action.rawValue]
        if action == .generate {
            fields["pngBase64"] = body.base64EncodedString()
        } else {
            guard let incoming = try JSONSerialization.jsonObject(with: body) as? [String: String]
            else { throw Failure.malformed }
            let allowed: Set<String> = action == .approve ? ["responseId", "artifactId", "sha256"] : ["responseId"]
            guard Set(incoming.keys) == allowed else { throw Failure.malformed }
            for (key, value) in incoming { fields[key] = value }
        }
        return try JSONSerialization.data(withJSONObject: fields)
    }
}
