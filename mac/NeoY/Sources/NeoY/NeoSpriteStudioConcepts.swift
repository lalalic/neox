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
        var maxBytes: Int { self == .generate ? 1_409_000 : 2048 }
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
        let mime = headers["content-type"]?.lowercased()
        guard mime == "application/json" || (action == .generate && mime == "image/png")
        else { return reply(415) }
        guard let body, !body.isEmpty else { return reply(400) }
        let limit = mime == "image/png" ? NeoSpriteStill.maxBytes : action.maxBytes
        guard body.count <= limit else { return reply(413) }
        return nil
    }

    static func command(_ action: Action, body: Data, requestKey: String? = nil,
                        contentType: String? = nil) throws -> Data {
        var fields: [String: String] = ["action": action == .generate ? "prepare" : action.rawValue]
        if action == .generate {
            if contentType?.lowercased() == "application/json" {
                guard let selected = try JSONSerialization.jsonObject(with: body) as? [String: String],
                      Set(selected.keys) == ["pngBase64", "style", "customStyle"],
                      let png = selected["pngBase64"], !png.isEmpty, png.utf8.count <= 1_398_104,
                      let style = selected["style"], !style.isEmpty, style.utf8.count <= 64,
                      let custom = selected["customStyle"], custom.utf8.count <= 1_600
                else { throw Failure.malformed }
                fields["pngBase64"] = png
                fields["instructions"] = try NeoSpriteStudioRelease.instructions(style: style, custom: custom)
            } else {
                fields["pngBase64"] = body.base64EncodedString()
                fields["instructions"] = try NeoSpriteStudioRelease.instructions(style: "comic", custom: "")
            }
            if let requestKey {
                guard let id = UUID(uuidString: requestKey), id.uuidString.lowercased() == requestKey
                else { throw Failure.malformed }
                fields["requestKey"] = requestKey
            }
        } else {
            guard let incoming = try JSONSerialization.jsonObject(with: body) as? [String: String]
            else { throw Failure.malformed }
            let allowed: Set<String> = action == .approve ? ["responseId", "artifactId", "sha256"] : ["responseId"]
            guard Set(incoming.keys) == allowed else { throw Failure.malformed }
            for (key, value) in incoming { fields[key] = value }
        }
        return try JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes)
    }

    /// Owner authentication and exact button intent have already been
    /// checked by the caller. No machine credential is exposed to Studio.
    static func request(
        _ action: Action, command: Data, bridge: String, port: UInt16
    ) async throws -> NeoDotsResponsesRoute.GatewayReply {
        let media = try await privateFiles(command, bridge: bridge, port: port)
        switch action {
        case .generate:
            guard media.status == 200 else {
                // A legacy server must not silently submit a different kind
                // of job when the selected-file-only adapter is unavailable.
                if media.status == 202 { throw URLError(.badServerResponse) }
                return media
            }
            guard let prepared = try JSONSerialization.jsonObject(with: media.body) as? [String: String],
                  Set(prepared.keys) == ["key", "input"],
                  let key = prepared["key"], key.hasPrefix("studio_"), key.count == 55,
                  key.dropFirst(7).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let input = prepared["input"], !input.isEmpty, input.utf8.count <= 16_000
            else { throw URLError(.badServerResponse) }
            let body = try JSONSerialization.data(withJSONObject: [
                "model": "neo/dots", "input": input, "stream": false
            ])
            return try await NeoDotsResponsesRoute.request(
                "POST", path: NeoDotsResponsesRoute.base, body: body,
                idempotencyKey: key, bridge: bridge, port: port
            )
        case .status:
            // The media service scopes the ID and produces a preview only
            // for a verified file. Confirm the matching standard response
            // before returning it to the signed-in owner.
            guard media.status == 200,
                  let status = try JSONSerialization.jsonObject(with: media.body) as? [String: Any],
                  let id = status["id"] as? String,
                  let phase = status["status"] as? String,
                  let caller = try JSONSerialization.jsonObject(with: command) as? [String: String],
                  caller["responseId"] == id
            else { return media }
            let response = try await NeoDotsResponsesRoute.request(
                "GET", path: NeoDotsResponsesRoute.base + "/" + id, body: nil,
                bridge: bridge, port: port
            )
            guard response.status == 200 else { return response }
            let result = try JSONSerialization.jsonObject(with: response.body) as? [String: Any]
            let expected = phase == "queued" ? "in_progress" : phase == "requires_action" ? "incomplete" : phase
            guard result?["id"] as? String == id,
                  result?["status"] as? String == expected
            else {
                // The worker may have advanced between the two reads.
                // Let the browser poll again without exposing an unverified
                // or unrelated preview.
                return .init(status: 200, body: try JSONSerialization.data(withJSONObject: [
                    "id": id, "status": "in_progress"
                ]))
            }
            return media
        case .approve, .cancel:
            return media
        }
    }

    private static func privateFiles(
        _ command: Data, bridge: String, port: UInt16
    ) async throws -> NeoDotsResponsesRoute.GatewayReply {
        let url = URL(string: "http://127.0.0.1:\(port)/dots/_machine/sprite-concepts")!
        var request = URLRequest(url: url, timeoutInterval: 9)
        request.httpMethod = "POST"
        request.setValue(NeoPersonalBrowser.host, forHTTPHeaderField: "Host")
        request.setValue(bridge, forHTTPHeaderField: "X-Neo-Personal-Gateway")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = command
        let (body, raw) = try await NeoPersonalUpstream.session.data(for: request)
        guard let response = raw as? HTTPURLResponse, body.count <= 7_100_000,
              response.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true
        else { throw URLError(.badServerResponse) }
        return .init(status: response.statusCode, body: body)
    }
}
