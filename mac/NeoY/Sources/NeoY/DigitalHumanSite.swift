import AppKit
import Foundation

/// The digital-human playground (数字人 Playground) as a Neo 小程序 on the
/// owner's Neo site, next to Sprite Studio and the recording plan:
/// `https://my.neo.qili2.com/digital-human/`. Neo.app keeps the native part
/// (`DigitalHumanLab`: source files, starting and watching each method's
/// command, run folders); the page is the workshop (sources, methods with
/// pros, cons and price, runs side by side, ratings, best pick) and registers
/// WebMCP tools (`digital_human_*`) so an agent in WebHelm Design Mode uses
/// the same page.
///
/// Every request needs the owner's personal-site cookie. The JSON API also
/// needs a same-origin fetch with the `x-neo-digital-human: v1` header; the
/// media route serves only files the lab references.
enum DigitalHumanSite {
    static let entry = "/digital-human/"
    static let alias = "/digital-human"
    static let statusPath = entry + "api/status"
    static let commandPath = entry + "api/command"
    static let mediaPrefix = entry + "media/"
    static let requestHeader = "x-neo-digital-human"
    static let requestIntent = "v1"
    static let sessionKey = "NeoDigitalHumanWebHelmSession"
    static var pageURL: URL { URL(string: NeoPersonalBrowser.origin + entry)! }

    private struct Asset { let name: String; let ext: String; let mime: String; let destination: String }
    private static let assets: [String: Asset] = [
        entry: Asset(name: "DigitalHuman", ext: "html", mime: "text/html; charset=utf-8", destination: "document"),
        entry + "style.css": Asset(name: "DigitalHumanStyle", ext: "css", mime: "text/css; charset=utf-8", destination: "style"),
        entry + "app.mjs": Asset(name: "DigitalHumanApp", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
        entry + "model-viewer.mjs": Asset(name: "SpriteStudioGNM", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
    ]

    static let security = RecordingPlanSite.security

    typealias Reply = RecordingPlanSite.Reply
    enum Route: Equatable { case page, status, command, media(String) }

    static func owns(_ path: String) -> Bool { path == alias || path.hasPrefix(entry) }

    static func route(_ path: String) -> Route? {
        if path == statusPath { return .status }
        if path == commandPath { return .command }
        if path.hasPrefix(mediaPrefix) { return .media(String(path.dropFirst(mediaPrefix.count))) }
        if path == alias || assets[path] != nil { return .page }
        return nil
    }

    static func page(method: String, path: String, headers: [String: String],
                     authenticate: (Bool) -> NeoPersonalBrowser.Proof?) -> Reply {
        let isAlias = path == alias
        guard let asset = assets[isAlias ? entry : path] else { return Reply(status: 404) }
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
        if isAlias { return Reply(status: 302, headers: security.merging(["Location": entry]) { _, new in new }) }
        guard let url = Bundle.main.url(forResource: asset.name, withExtension: asset.ext),
              let data = try? Data(contentsOf: url), !data.isEmpty, data.count <= 600_000 else { return Reply(status: 503) }
        var out = security
        if document, let cookie = proof.cookie { out["Set-Cookie"] = cookie }
        if method == "HEAD" { out["Content-Length"] = String(data.count); out["Content-Type"] = asset.mime }
        return Reply(status: 200, body: method == "HEAD" ? nil : data, contentType: asset.mime, headers: out)
    }

    static func rejection(_ route: Route, method: String, headers: [String: String], body: Data?,
                          authenticated: () -> Bool) -> Reply? {
        let allowed: [String]
        switch route {
        case .status: allowed = ["GET"]
        case .command: allowed = ["POST"]
        case .media: allowed = ["GET", "HEAD"]
        case .page: return Reply(status: 404)
        }
        guard allowed.contains(method) else {
            return Reply(status: 405, headers: security.merging(["Allow": allowed.joined(separator: ", ")]) { _, new in new })
        }
        guard headers["service-worker"] == nil, headers["sec-fetch-site"] == "same-origin" else { return Reply(status: 403) }
        switch route {
        case .status:
            guard headers[requestHeader] == requestIntent else { return Reply(status: 403) }
        case .command:
            guard headers["origin"] == NeoPersonalBrowser.origin, headers[requestHeader] == requestIntent,
                  headers["content-type"]?.lowercased().hasPrefix("application/json") == true else { return Reply(status: 403) }
            guard let body, !body.isEmpty else { return Reply(status: 400) }
            guard body.count <= 64_000 else { return Reply(status: 413) }
        case .media:
            guard ["video", "audio", "image", "empty"].contains(headers["sec-fetch-dest"] ?? "") else { return Reply(status: 403) }
        case .page: break
        }
        guard authenticated() else { return Reply(status: 401) }
        return nil
    }

    static func json(_ object: Any, status: Int = 200) -> Reply { RecordingPlanSite.json(object, status: status) }

    private static func any(_ value: Int?) -> Any { value.map { $0 as Any } ?? NSNull() }
    private static func iso(_ date: Date?) -> Any { date.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull() }

    // MARK: data for the page

    @MainActor
    static func statusObject(lab: DigitalHumanLab = .shared) -> [String: Any] {
        let methods: [[String: Any]] = lab.methods.map { m in
            var o: [String: Any] = [
                "id": m.id, "name": m.name, "family": m.family, "provider": m.provider, "runs_on": m.runsOn,
                "free": m.free, "usd_per_output_second": m.usdPerOutputSecond, "keeps_background": m.keepsBackground,
                "needs": m.needs, "pros": m.pros, "cons": m.cons, "runnable": m.runnable,
            ]
            if let v = m.usdPerInputVideoSecond { o["usd_per_input_video_second"] = v }
            if let v = m.inputVideoBilledMaxS { o["input_video_billed_max_s"] = v }
            if let v = m.estWallSPerOutputS { o["est_wall_s_per_output_s"] = v }
            if let v = m.estWallFixedS { o["est_wall_fixed_s"] = v }
            if let v = m.maxVoiceS { o["max_voice_s"] = v }
            if let v = m.note { o["note"] = v }
            return o
        }
        let sources: [[String: Any]] = lab.lab.sources.map { s in
            var o: [String: Any] = ["id": s.id, "kind": s.kind, "label": s.label, "path": s.path, "media_url": mediaPrefix + "s/" + s.id]
            if let v = s.durationS { o["duration_s"] = v }
            if let v = s.note { o["note"] = v }
            return o
        }
        let runs: [[String: Any]] = lab.lab.runs.map { r in
            var o: [String: Any] = [
                "id": r.id, "method": r.method, "method_name": r.methodName ?? lab.method(r.method)?.name ?? r.method,
                "status": r.status, "created_at": iso(r.createdAt), "started_at": iso(r.startedAt), "finished_at": iso(r.finishedAt),
                "imported": r.imported ?? false, "output_path": r.output ?? NSNull(),
                "ratings": ["lip_sync": any(r.ratings.lipSync), "realism": any(r.ratings.realism),
                            "identity": any(r.ratings.identity), "background": any(r.ratings.background),
                            "overall": any(r.ratings.overall)] as [String: Any],
            ]
            for (k, v) in [("request_id", r.requestId), ("video", r.video), ("voice", r.voice), ("prompt", r.prompt), ("cost_note", r.costNote),
                           ("notes", r.notes), ("error", r.error)] { if let v { o[k] = v } }
            for (k, v) in [("wall_s", r.wallS), ("gpu_s", r.gpuS), ("cost_usd", r.costUsd), ("estimated_usd", r.estimatedUsd), ("budget_usd", r.budgetUsd), ("output_duration_s", r.outputDurationS),
                           ("usd_per_minute", r.usdPerMinute), ("score", r.ratings.mean)] { if let v { o[k] = v } }
            if ["running", "stopping"].contains(r.status), let start = r.startedAt { o["elapsed_s"] = Int(Date().timeIntervalSince(start)) }
            if let normalized = lab.normalizedInput(r.id) { o["normalized_input"] = normalized }
            if lab.canResume(r) { o["can_resume"] = true }
            if r.status == "done" { o["media_url"] = mediaPrefix + "r/" + r.id }
            return o
        }
        return ["page_url": pageURL.absoluteString, "folder": lab.directory.path, "methods": methods,
                "sources": sources, "runs": runs, "summary": lab.summary(),
                "running": lab.lab.runs.filter { ["running", "stopping"].contains($0.status) }.count,
                "storage_error": lab.storageError.map { $0 as Any } ?? NSNull()]
    }

    // MARK: commands from the page

    @MainActor
    static func perform(_ body: Data, lab: DigitalHumanLab = .shared) async -> Reply {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let command = object["command"] as? String else { return json(["error": "command is required"], status: 400) }
        let args = object["args"] as? [String: Any] ?? [:]
        func fail(_ message: String) -> Reply { json(["error": message], status: 422) }
        func string(_ key: String) -> String? {
            guard let v = args[key] as? String else { return nil }
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t
        }
        func number(_ key: String) -> Double? { (args[key] as? NSNumber)?.doubleValue ?? (args[key] as? String).flatMap(Double.init) }
        var extra: [String: Any] = [:]
        do {
            switch command {
            case "add_source":
                guard let path = string("path") else { return fail("path is required") }
                extra["source"] = try await lab.addSource(path: path, kind: string("kind"), label: string("label"), note: string("note")).id
            case "remove_source":
                guard let id = string("source_id") else { return fail("source_id is required") }
                try lab.removeSource(id)
            case "start_run":
                guard let method = string("method") else { return fail("method is required") }
                extra["run"] = try await lab.start(method: method, video: string("video"), voice: string("voice"),
                                             prompt: string("prompt"), confirmUSD: number("confirm_cost_usd"), requestID: string("request_id")).id
            case "cancel_run":
                guard let id = string("run_id") else { return fail("run_id is required") }
                try lab.cancel(id)
            case "resume_run":
                guard let id = string("run_id") else { return fail("run_id is required") }
                try lab.resume(id)
            case "import_result":
                guard let path = string("path") else { return fail("path is required") }
                extra["run"] = try await lab.importResult(path: path, method: string("method"), label: string("label"),
                                                          video: string("video"), voice: string("voice"), costUSD: number("cost_usd"),
                                                          wallS: number("wall_s"), notes: string("notes")).id
            case "rate_run":
                guard let id = string("run_id") else { return fail("run_id is required") }
                var ratings: [String: Int?] = [:]
                for key in ["lip_sync", "realism", "identity", "background", "overall"] where args.keys.contains(key) {
                    // .some keeps a JSON null as "clear this score" (a bare nil would drop the key).
                    ratings[key] = .some((args[key] as? NSNumber)?.intValue)
                }
                try lab.rate(id, ratings: ratings, notes: args.keys.contains("notes") ? (args["notes"] as? String ?? "") : nil)
            case "delete_run":
                guard let id = string("run_id") else { return fail("run_id is required") }
                try lab.deleteRun(id)
            case "read_log":
                guard let id = string("run_id"), let text = lab.logText(id) else { return fail("No log for that run") }
                return json(["ok": true, "run_id": id, "log": text])
            case "reveal":
                if let id = string("run_id"), let out = lab.run(id)?.output, FileManager.default.fileExists(atPath: out) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: out)])
                } else if let id = string("source_id"), let s = lab.source(id) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.path)])
                } else {
                    NSWorkspace.shared.open(lab.directory)
                }
            default:
                return fail("Unknown command \(command)")
            }
        } catch {
            return fail(error.localizedDescription)
        }
        var reply: [String: Any] = ["ok": true, "status": statusObject(lab: lab)]
        reply.merge(extra) { _, new in new }
        return json(reply)
    }
}
