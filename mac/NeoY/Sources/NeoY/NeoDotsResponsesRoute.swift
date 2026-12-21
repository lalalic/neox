import Foundation

/// Exact matching keeps personal Codex and public Models unchanged. The
/// `neo/<host>s` namespace (neo/dots, neo/duets, ...) belongs to Neos: each
/// host's model pool is owner-registered data inside Neos, which accepts or
/// rejects the alias. No host is named here.
enum NeoDotsResponsesRoute {
    static let base = "/neo-model/v1/responses"

    /// `neo/` + host name + `s`; a host name is a lowercase letter followed by
    /// lowercase letters, digits or `-`, at most 24 characters.
    static func isNeosModel(_ model: String) -> Bool {
        guard model.hasPrefix("neo/"), model.hasSuffix("s") else { return false }
        let name = model.utf8.dropFirst(4).dropLast()
        guard let first = name.first, (97...122).contains(first), (1...24).contains(name.count) else { return false }
        return name.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }
    static func command(method: String, path: String, body: Data?, idempotencyKey: String?) -> Data? {
        if path == base && method == "POST" {
            guard let body, body.count <= 64 * 1024,
                  let input = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let model = input["model"] as? String, isNeosModel(model) else { return nil }
            var command: [String: Any] = ["action": "create", "body": input]
            if let idempotencyKey { command["key"] = idempotencyKey }
            return try? JSONSerialization.data(withJSONObject: command)
        }
        guard path.hasPrefix(base + "/") else { return nil }
        let parts = path.dropFirst(base.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard let id = parts.first, id.hasPrefix("resp_dots_"), id.utf8.count == 58,
              id.utf8.dropFirst(10).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              (parts.count == 1 && method == "GET" || parts.count == 2 && parts[1] == "cancel" && method == "POST"),
              body?.isEmpty != false else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["action": method == "GET" ? "get" : "cancel", "id": String(id)])
    }

    struct GatewayReply: Sendable {
        let status: Int
        let body: Data
    }

    // Shared standard Responses transport. External callers first pass the
    // usual machine route gate. The native Studio caller constructs only its
    // own signed-in selection's request, never arbitrary browser input.
    static func proxy(_ command: Data, bridge: String, port: UInt16) async throws -> GatewayReply {
        let url = URL(string: "http://127.0.0.1:\(port)/dots/_machine/responses")!
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.setValue(NeoPersonalBrowser.host, forHTTPHeaderField: "Host")
        request.setValue(bridge, forHTTPHeaderField: "X-Neo-Personal-Gateway")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = command
        let (body, raw) = try await NeoPersonalUpstream.session.data(for: request)
        guard let reply = raw as? HTTPURLResponse, body.count <= 65536,
              reply.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true
        else { throw URLError(.badServerResponse) }
        return GatewayReply(status: reply.statusCode, body: body)
    }

    static func request(
        _ method: String, path: String, body: Data?, idempotencyKey: String? = nil,
        bridge: String, port: UInt16
    ) async throws -> GatewayReply {
        guard let command = command(method: method, path: path, body: body, idempotencyKey: idempotencyKey)
        else { throw URLError(.badURL) }
        return try await proxy(command, bridge: bridge, port: port)
    }
}
