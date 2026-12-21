import CryptoKit
import Foundation

/// Only owner-browser Studio operations can request an appearance change.
enum NeoSpriteStudioAppearance {
    enum Action: String, CaseIterable {
        case status, apply, revert
        var endpoint: String { NeoSpriteStudioWeb.entry + "api/appearance/" + rawValue }
        var intent: String { "sprite-appearance-\(rawValue)-v1" }
    }
    struct Revert: Decodable, Sendable {
        let expectedRevision: Int
        let requestId: String
    }
    struct Apply: Decodable, Sendable {
        let expectedRevision: Int
        let requestId: String
        let responseId: String
        let artifactId: String
        let sha256: String
        let jobId: String
        let meshSHA256: String

        var selection: [String: String] { ["responseId":responseId, "artifactId":artifactId, "sha256":sha256] }
        var job: [String: String] { ["jobId":jobId, "sha256":sha256] }
        var commitment: String {
            [responseId, artifactId, sha256, jobId, meshSHA256].joined(separator: ":")
        }
    }
    enum Operation: Sendable { case status, apply(Apply), revert(Revert) }
    enum Failure: Error { case invalid, unavailable, noMatch }
    static let maxBytes = 2_048

    static func action(_ path: String) -> Action? { Action.allCases.first { $0.endpoint == path } }

    static func rejection(_ action: Action, method: String, target: String, headers: [String: String],
                          body: Data?, enabled: Bool, authenticate: () -> Bool) -> NeoSpriteStudioWeb.Reply? {
        func code(_ status: Int) -> NeoSpriteStudioWeb.Reply { .init(status: status) }
        guard enabled, action.endpoint == target else { return code(404) }
        guard method == "POST" else {
            var reply = code(405)
            reply.headers["Allow"] = "POST"
            return reply
        }
        guard headers["origin"] == NeoPersonalBrowser.origin, headers["sec-fetch-site"] == "same-origin",
              headers["x-neo-sprite-processing"] == action.intent, headers["service-worker"] == nil
        else { return code(403) }
        guard authenticate() else { return code(401) }
        guard headers["content-type"]?.lowercased() == "application/json" else { return code(415) }
        guard let body, !body.isEmpty else { return code(400) }
        guard body.count <= maxBytes else { return code(413) }
        return nil
    }

    private static func valid(_ revision: Int, _ requestID: String) -> Bool {
        (0..<9_000_000_000).contains(revision)
            && UUID(uuidString: requestID)?.uuidString.lowercased() == requestID
    }

    static func operation(_ action: Action, body: Data) throws -> Operation {
        guard let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { throw Failure.invalid }
        switch action {
        case .status:
            guard fields.isEmpty else { throw Failure.invalid }
            return .status
        case .revert:
            guard Set(fields.keys) == ["expectedRevision","requestId"],
                  let v = try? JSONDecoder().decode(Revert.self, from: body),
                  valid(v.expectedRevision, v.requestId)
            else { throw Failure.invalid }
            return .revert(v)
        case .apply:
            guard Set(fields.keys) == ["expectedRevision","requestId","responseId","artifactId",
                                       "sha256","jobId","meshSHA256"],
                  let v = try? JSONDecoder().decode(Apply.self, from: body),
                  valid(v.expectedRevision, v.requestId),
                  NeoSpriteStudioGNM.hex(v.responseId, size: 48, prefix: "resp_dots_"),
                  NeoSpriteStudioGNM.hex(v.artifactId, size: 48, prefix: "spv_"),
                  NeoSpriteStudioGNM.hex(v.sha256, size: 64),
                  NeoSpriteStudioGNM.hex(v.jobId, size: 48),
                  NeoSpriteStudioGNM.hex(v.meshSHA256, size: 64)
            else { throw Failure.invalid }
            return .apply(v)
        }
    }

    static func matches(_ data: Data?, _ selection: Apply) -> Bool {
        guard let data, let v = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return v["status"] as? String == "ready"
            && v["model"] as? String == NeoSpriteStudioGNM.model
            && v["format"] as? String == "glb"
            && v["responseId"] as? String == selection.responseId
            && v["artifactId"] as? String == selection.artifactId
            && v["sha256"] as? String == selection.sha256
            && v["meshSHA256"] as? String == selection.meshSHA256
            && (v["vertices"] as? Int).map { (1...NeoSpriteModelAsset.maxVertices).contains($0) } == true
            && (v["triangles"] as? Int).map { (1...NeoSpriteModelAsset.maxTriangles).contains($0) } == true
    }

    private static func asset(_ selected: Apply, bridge: String, adapterPort: UInt16, gnmRoot: URL) async throws -> NeoSpriteModelAsset {
        guard try await NeoSpriteStudioGNM.approvedSelection(selected.selection, bridge: bridge, port: adapterPort) != nil
        else { throw Failure.noMatch }
        let status = try await NeoSpriteStudioGNM.request(.status, fields: selected.job, bridge: bridge,
                                                         port: adapterPort, root: gnmRoot)
        guard status.status == 200, matches(status.body, selected) else { throw Failure.noMatch }
        let mesh = try await NeoSpriteStudioGNM.request(.mesh, fields: selected.job, bridge: bridge,
                                                       port: adapterPort, root: gnmRoot)
        guard mesh.status == 200, let wire = mesh.body,
              SHA256.hash(data: wire).map({ String(format: "%02x", $0) }).joined() == selected.meshSHA256
        else { throw Failure.noMatch }
        // A cancelled or expired preview cannot be resurrected by a delayed mesh response.
        let latest = try await NeoSpriteStudioGNM.request(.status, fields: selected.job, bridge: bridge,
                                                         port: adapterPort, root: gnmRoot)
        guard latest.status == 200, matches(latest.body, selected) else { throw Failure.noMatch }
        let asset = NeoSpriteModelAsset(sha256: selected.meshSHA256, glb: wire)
        // The exact bytes must parse to the topology the worker announced.
        let model = try asset.inspect()
        guard let state = try? JSONSerialization.jsonObject(with: latest.body ?? Data()) as? [String: Any],
              state["vertices"] as? Int == model.vertices, state["triangles"] as? Int == model.triangles
        else { throw Failure.noMatch }
        return asset
    }

    static func request(_ operation: Operation, store: NeoSpriteAppearanceStore, bridge: String?,
                        adapterPort: UInt16, gnmRoot: URL) async -> NeoSpriteStudioWeb.Reply {
        func json(_ v: NeoSpriteAppearanceStore.Snapshot) throws -> NeoSpriteStudioWeb.Reply {
            .init(status: 200, body: try JSONEncoder().encode(v), contentType: "application/json; charset=utf-8")
        }
        do {
            switch operation {
            case .status:
                return try json(await store.snapshot())
            case let .apply(v):
                if let receipt = try await store.fulfilled(revision: v.expectedRevision, requestID: v.requestId,
                                                          commitment: v.commitment) {
                    return try json(receipt)
                }
                guard let bridge else { throw Failure.unavailable }
                let staged = try await asset(v, bridge: bridge, adapterPort: adapterPort, gnmRoot: gnmRoot)
                guard !Task.isCancelled else { return .init(status: 409) }
                return try json(await store.apply(staged, revision: v.expectedRevision, requestID: v.requestId,
                                                  commitment: v.commitment))
            case let .revert(v):
                guard !Task.isCancelled else { return .init(status: 409) }
                return try json(await store.revert(revision: v.expectedRevision, requestID: v.requestId))
            }
        } catch Failure.noMatch {
            return .init(status: 409)
        } catch NeoSpriteAppearanceStore.Failure.stale {
            return .init(status: 409)
        } catch NeoSpriteAppearanceStore.Failure.noPrior {
            return .init(status: 409)
        } catch NeoSpriteAppearanceStore.Failure.reusedRequest {
            return .init(status: 409)
        } catch NeoSpriteModelAsset.Failure.malformed {
            return .init(status: 422)
        } catch {
            return .init(status: 503)
        }
    }
}
