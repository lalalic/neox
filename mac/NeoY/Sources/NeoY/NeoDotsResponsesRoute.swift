import Foundation

/// Exact matching keeps personal Codex and public Models unchanged.
enum NeoDotsResponsesRoute {
    static let base = "/neo-model/v1/responses"
    static func command(method: String, path: String, body: Data?, idempotencyKey: String?) -> Data? {
        if path == base && method == "POST" {
            guard let body, body.count <= 64 * 1024,
                  let input = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  input["model"] as? String == "neo/dots" else { return nil }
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
}
