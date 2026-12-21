import CryptoKit
import Darwin
import Foundation

/// Owner-signed ingress for the local Studio 3D worker: approved Step 2 concept
/// -> textured 3D sprite (Hyper3D Rodin GLB). No renderer mutation.
/// (Route names keep their original `gnm` wire identifiers.)
enum NeoSpriteStudioGNM {
    enum Action: String, CaseIterable {
        case start, status, mesh, cancel

        var endpoint: String { NeoSpriteStudioWeb.entry + "api/gnm/" + rawValue }
        var intent: String { "local-gnm-\(rawValue)-v1" }
    }

    private struct LocalEndpoint: Decodable {
        let version: Int
        let port: UInt16
        let key: String
    }

    enum Failure: Error { case invalid, unavailable }

    static let maxBytes = 1_024
    static let model = "Hyper3D Rodin Gen-2.5"
    private static let maxPNGBytes = 5 * 1024 * 1024
    private static let maxMeshBytes = NeoSpriteModelAsset.maxBytes
    private static let pngHeader = Data([137, 80, 78, 71, 13, 10, 26, 10])

    static func action(_ path: String) -> Action? { Action.allCases.first { $0.endpoint == path } }

    static func rejection(_ action: Action, method: String, target: String, headers: [String: String],
                          body: Data?, enabled: Bool, authenticate: () -> Bool) -> NeoSpriteStudioWeb.Reply? {
        func code(_ value: Int) -> NeoSpriteStudioWeb.Reply { .init(status: value) }
        guard enabled, target == action.endpoint else { return code(404) }
        guard method == "POST" else {
            var out = code(405)
            out.headers["Allow"] = "POST"
            return out
        }
        guard headers["origin"] == NeoPersonalBrowser.origin,
              headers["sec-fetch-site"] == "same-origin",
              headers["x-neo-sprite-processing"] == action.intent,
              headers["service-worker"] == nil else { return code(403) }
        guard authenticate() else { return code(401) }
        guard headers["content-type"]?.lowercased() == "application/json" else { return code(415) }
        guard let body, !body.isEmpty else { return code(400) }
        guard body.count <= maxBytes else { return code(413) }
        return nil
    }

    static func hex(_ value: String?, size: Int, prefix: String = "") -> Bool {
        guard let value, value.hasPrefix(prefix), value.utf8.count == size + prefix.utf8.count else { return false }
        return value.utf8.dropFirst(prefix.utf8.count).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func fields(_ action: Action, body: Data) throws -> [String: String] {
        guard let input = try? JSONSerialization.jsonObject(with: body) as? [String: String],
              hex(input["sha256"], size: 64) else { throw Failure.invalid }
        if action == .start {
            guard Set(input.keys) == ["responseId", "artifactId", "sha256"],
                  hex(input["responseId"], size: 48, prefix: "resp_dots_"),
                  hex(input["artifactId"], size: 48, prefix: "spv_") else { throw Failure.invalid }
        } else {
            guard Set(input.keys) == ["jobId", "sha256"], hex(input["jobId"], size: 48) else { throw Failure.invalid }
        }
        return input
    }

    /// Reject any unapproved or stale preview even if the browser already saw a matching ID.
    static func approvedPNG(from status: Data, selection: [String: String]) -> Data? {
        guard let state = try? JSONSerialization.jsonObject(with: status) as? [String: Any],
              state["id"] as? String == selection["responseId"],
              state["status"] as? String == "completed",
              state["approved"] as? Bool == true,
              state["artifactId"] as? String == selection["artifactId"],
              state["sha256"] as? String == selection["sha256"],
              let encoded = state["previewPNG"] as? String, encoded.utf8.count <= 6_990_508,
              let png = Data(base64Encoded: encoded), png.count <= maxPNGBytes,
              png.starts(with: pngHeader),
              SHA256.hash(data: png).map({ String(format: "%02x", $0) }).joined() == selection["sha256"]
        else { return nil }
        return png
    }

    static func approvedSelection(_ selection: [String: String], bridge: String, port: UInt16) async throws -> Data? {
        guard let responseID = selection["responseId"], hex(responseID, size: 48, prefix: "resp_dots_")
        else { throw Failure.invalid }
        let body = try JSONEncoder().encode(["responseId": responseID])
        let command = try NeoSpriteStudioConcepts.command(.status, body: body)
        let state = try await NeoSpriteStudioConcepts.request(.status, command: command, bridge: bridge, port: port)
        guard state.status == 200 else { return nil }
        return approvedPNG(from: state.body, selection: selection)
    }

    private static func endpoint(root: URL) throws -> LocalEndpoint {
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw Failure.unavailable }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0
        else { throw Failure.unavailable }
        let fd = openat(dir, "endpoint.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
              (info.st_mode & 0o077) == 0, (1...512).contains(info.st_size),
              let bytes = try file.read(upToCount: 513), bytes.count <= 512,
              let endpoint = try? JSONDecoder().decode(LocalEndpoint.self, from: bytes),
              endpoint.version == 1, endpoint.port > 1024, hex(endpoint.key, size: 64)
        else { throw Failure.unavailable }
        return endpoint
    }

    static func request(_ action: Action, fields: [String: String], bridge: String, port: UInt16,
                        root: URL)
                        async throws -> NeoSpriteStudioWeb.Reply {
        let local = try endpoint(root: root)
        let url = URL(string: "http://127.0.0.1:\(local.port)/fit/" + action.rawValue)!
        var req = URLRequest(url: url, timeoutInterval: action == .mesh ? 30 : 10)
        req.httpMethod = "POST"
        req.setValue(local.key, forHTTPHeaderField: "X-Neo-Studio-Worker")
        if action == .start {
            guard let png = try await approvedSelection(fields, bridge: bridge, port: port) else {
                return .init(status: 409)
            }
            req.setValue(fields["responseId"], forHTTPHeaderField: "X-Neo-Approved-Response")
            req.setValue(fields["artifactId"], forHTTPHeaderField: "X-Neo-Approved-Artifact")
            req.setValue(fields["sha256"], forHTTPHeaderField: "X-Neo-Approved-PNG")
            req.setValue("image/png", forHTTPHeaderField: "Content-Type")
            req.httpBody = png
        } else {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(fields)
        }
        // This transport does not carry browser cookies or forward redirects.
        let (data, raw) = try await NeoPersonalUpstream.session.data(for: req)
        guard let res = raw as? HTTPURLResponse,
              [200, 202, 400, 404, 409, 413, 429, 503].contains(res.statusCode),
              let mime = res.value(forHTTPHeaderField: "Content-Type") else { throw Failure.unavailable }
        if action == .mesh && res.statusCode == 200 {
            guard mime == "model/gltf-binary", data.count <= maxMeshBytes, data.starts(with: [0x67, 0x6C, 0x54, 0x46])
            else { throw Failure.unavailable }
            return .init(status: 200, body: data, contentType: mime)
        }
        guard mime == "application/json", data.count <= 4_096 else { throw Failure.unavailable }
        return .init(status: res.statusCode, body: data, contentType: "application/json; charset=utf-8")
    }
}
