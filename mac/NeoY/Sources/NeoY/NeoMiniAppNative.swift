import Foundation

/// What only Neo.app can do for a mini app: record this screen, dress the
/// desktop Sprite, reach the paired node. An app's own service asks here over
/// loopback with the token `neo app` gave it, and gets only the abilities its
/// `mini-app.json` lists in `native`. No page and no remote caller can.
enum NeoMiniAppNative {
    static let prefix = "/_neo/native/"
    typealias Reply = NeoMiniAppHost.Reply

    static func owns(_ path: String) -> Bool { path.hasPrefix(prefix) }
    static func maxBytes(_ path: String) -> Int? { owns(path) ? 512 * 1024 : nil }
    private static func problem(_ text: String, _ status: Int) -> Reply { NeoMiniAppHost.json(["error": text], status) }

    static func respond(_ path: String, token: String?, body: Data?, home: URL) async -> Reply {
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let app = NeoMiniApp.load(parts[0], home: home), let run = app.run(),
              let token, NeoMiniApp.same(token, run.token) else { return Reply(status: 401) }
        guard app.native.contains(parts[1]) else { return problem("This app has no access to \(parts[1])", 403) }
        let data = body ?? Data("{}".utf8)
        guard let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Reply(status: 400) }
        switch parts[1] {
        case "recording-plan": return await recordingPlan(parts[2], data)
        case "desktop-sprite": return await desktopSprite(parts[2], data, files: app.files)
        case "paired-node": return await pairedNode(parts[2], input)
        default: return Reply(status: 404)
        }
    }

    // MARK: recording plan

    @MainActor
    private static func recordingPlan(_ operation: String, _ data: Data) async -> Reply {
        switch operation {
        case "status": return NeoMiniAppHost.json(RecordingPlanSite.statusObject())
        case "command": return await RecordingPlanSite.perform(data)
        case "media":
            guard let input = try? JSONDecoder().decode([String: String].self, from: data), let id = input["id"],
                  let url = await RecordingPlanSite.playableURL(id) else { return Reply(status: 404) }
            return NeoMiniAppHost.json(["path": url.path])
        default: return Reply(status: 404)
        }
    }

    // MARK: desktop Sprite

    struct Change: Decodable {
        let expectedRevision: Int, requestId: String
        let commitment: String?, sha256: String?, file: String?, vertices: Int?, triangles: Int?
    }
    /// The app checked that the owner approved this model. Here the bytes are
    /// checked and parsed again before they replace what the desktop shows.
    static func asset(_ change: Change, files: URL) throws -> NeoSpriteModelAsset {
        guard let sha = change.sha256, change.file == "models/\(sha).glb", NeoMiniApp.isDigest(sha)
        else { throw NeoSpriteModelAsset.Failure.malformed }
        let root = files.resolvingSymlinksInPath(), url = root.appendingPathComponent("models/\(sha).glb").resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/"), let glb = try? Data(contentsOf: url), glb.count <= NeoSpriteModelAsset.maxBytes,
              NeoSpriteModelAsset.digest(glb) == sha else { throw NeoSpriteModelAsset.Failure.malformed }
        let asset = NeoSpriteModelAsset(sha256: sha, glb: glb), model = try asset.inspect()
        guard model.vertices == change.vertices, model.triangles == change.triangles else { throw NeoSpriteModelAsset.Failure.malformed }
        return asset
    }
    @MainActor
    static func desktopSprite(_ operation: String, _ data: Data, files: URL, store: NeoSpriteAppearanceStore = .shared) async -> Reply {
        func state(_ value: NeoSpriteAppearanceStore.Snapshot) throws -> Reply {
            Reply(status: 200, body: try JSONEncoder().encode(value), contentType: "application/json; charset=utf-8")
        }
        do {
            if operation == "status" { return try state(store.snapshot()) }
            guard let change = try? JSONDecoder().decode(Change.self, from: data), change.expectedRevision >= 0,
                  UUID(uuidString: change.requestId) != nil else { return Reply(status: 422) }
            switch operation {
            case "revert": return try state(store.revert(revision: change.expectedRevision, requestID: change.requestId))
            case "fulfilled", "apply":
                guard let commitment = change.commitment, !commitment.isEmpty, commitment.utf8.count <= 400 else { return Reply(status: 422) }
                let before = try store.fulfilled(revision: change.expectedRevision, requestID: change.requestId, commitment: commitment)
                if operation == "fulfilled" {
                    let value = try before.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
                    return NeoMiniAppHost.json(["done": before != nil, "state": value ?? NSNull()])
                }
                if let before { return try state(before) }
                return try state(store.apply(asset(change, files: files), revision: change.expectedRevision,
                                             requestID: change.requestId, commitment: commitment))
            default: return Reply(status: 404)
            }
        } catch NeoSpriteModelAsset.Failure.malformed {
            return problem("这版模型不兼容桌面 Sprite", 422)
        } catch let failure as NeoSpriteAppearanceStore.Failure {
            if case .unavailable = failure { return Reply(status: 503) }
            return problem("桌面外观已更新", 409)
        } catch { return Reply(status: 503) }
    }

    // MARK: paired node

    private static func pairedNode(_ operation: String, _ input: [String: Any]) async -> Reply {
        guard operation == "invoke", let command = input["command"] as? String, !command.isEmpty else { return Reply(status: 404) }
        do { return NeoMiniAppHost.json(["answer": try await NeoYNodeService().execute("invoke work " + command)]) }
        catch { return problem(error.localizedDescription, 503) }
    }
}
