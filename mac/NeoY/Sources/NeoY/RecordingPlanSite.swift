import AVFoundation
import AppKit
import Foundation
import RecordingPlanKit

/// The recording plan (录制计划) workshop as a site app on the owner's Neo
/// site, next to Sprite Studio: `https://my.neo.qili2.com/recording-plan/`.
/// Neo.app keeps the native parts (screen, camera, microphone, speech, the
/// take files and the floating prompt panel that stays out of screen
/// recordings); the page is the workshop: the plan, existing footage, takes,
/// evaluation and editing, and it registers WebMCP tools so an agent in
/// WebHelm Design Mode can read and drive the same plan.
///
/// Every request needs the owner's personal-site cookie. The JSON API also
/// needs a same-origin fetch with the `x-neo-recording-plan: v1` header; the
/// media route serves only files the open plan references.
enum RecordingPlanSite {
    static let entry = "/recording-plan/"
    static let alias = "/recording-plan"
    static let statusPath = entry + "api/status"
    static let commandPath = entry + "api/command"
    static let mediaPrefix = entry + "media/"
    static let requestHeader = "x-neo-recording-plan"
    static let requestIntent = "v1"
    static var pageURL: URL { URL(string: NeoPersonalBrowser.origin + entry)! }

    private struct Asset { let name: String; let ext: String; let mime: String; let destination: String }
    private static let assets: [String: Asset] = [
        entry: Asset(name: "RecordingPlan", ext: "html", mime: "text/html; charset=utf-8", destination: "document"),
        entry + "style.css": Asset(name: "RecordingPlanStyle", ext: "css", mime: "text/css; charset=utf-8", destination: "style"),
        entry + "app.mjs": Asset(name: "RecordingPlanApp", ext: "mjs", mime: "text/javascript; charset=utf-8", destination: "script"),
    ]

    static let security: [String: String] = [
        "Cache-Control": "no-store",
        "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' data:; media-src 'self'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'; worker-src 'none'; object-src 'none'",
        "Permissions-Policy": "camera=(), microphone=(), geolocation=()",
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff",
        "Cross-Origin-Resource-Policy": "same-origin",
        "Cross-Origin-Opener-Policy": "same-origin",
        "X-Frame-Options": "DENY",
    ]

    struct Reply {
        let status: Int
        var body: Data? = nil
        var contentType = "text/plain; charset=utf-8"
        var headers: [String: String] = security
    }

    enum Route: Equatable { case page, status, command, media(String) }

    static func owns(_ path: String) -> Bool { path == alias || path.hasPrefix(entry) }

    static func route(_ path: String) -> Route? {
        if path == statusPath { return .status }
        if path == commandPath { return .command }
        if path.hasPrefix(mediaPrefix) { return .media(String(path.dropFirst(mediaPrefix.count))) }
        if path == alias || assets[path] != nil { return .page }
        return nil
    }

    // MARK: page assets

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

    /// Checks shared by the JSON API (`write` adds the POST rules) and media.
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
            guard body.count <= 256_000 else { return Reply(status: 413) }
        case .media:
            guard ["video", "audio", "image", "empty"].contains(headers["sec-fetch-dest"] ?? "") else { return Reply(status: 403) }
        case .page: break
        }
        guard authenticated() else { return Reply(status: 401) }
        return nil
    }

    static func json(_ object: Any, status: Int = 200) -> Reply {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return Reply(status: status, body: data, contentType: "application/json; charset=utf-8")
    }

    // MARK: data for the page

    @MainActor
    static func statusObject(store: CaptureTourStore = .shared, controller: RecordingPlanController = .shared) -> [String: Any] {
        let plans: [[String: Any]] = store.listPlans().map { ["tour_id": $0.id, "title": $0.title, "shots": $0.shots, "kept": $0.kept] }
        guard let plan = store.plan, let session = store.session else {
            return ["state": "idle", "plans": plans, "page_url": pageURL.absoluteString]
        }
        let recorder = controller.recorder
        let phase: String = {
            switch recorder.phase {
            case .idle: "idle"
            case .preparing: "preparing"
            case .ready: "ready"
            case .countdown: "countdown"
            case .recording: "recording"
            case .finishing: "finishing"
            case .review: "review"
            case .failed: "failed"
            }
        }()
        let shots: [[String: Any]] = plan.shots.enumerated().map { index, shot in
            let decision = session.decisions[shot.id]
            let existing: [[String: Any]] = (shot.existing ?? []).enumerated().map { i, item in
                var object: [String: Any] = ["source": item.source, "index": i]
                if let v = item.captureID { object["capture_id"] = v }
                if let v = item.title { object["title"] = v }
                if let v = item.status { object["status"] = v }
                object["status_label"] = item.statusLabel ?? item.status ?? ""
                if let v = item.producedOn { object["produced_on"] = v }
                if let v = item.durationS { object["duration_s"] = v }
                if let v = item.note { object["note"] = v }
                if let url = store.existingURL(item.markcut) { object["markcut_path"] = url.path }
                for key in ["preview", "video"] {
                    let path = key == "preview" ? item.preview : item.video
                    if let url = store.existingURL(path), FileManager.default.fileExists(atPath: url.path) {
                        object[key + "_url"] = mediaPrefix + "e/\(shot.id)/\(i)/\(key)"
                        object[key + "_path"] = url.path
                    }
                }
                return object
            }
            let takes: [[String: Any]] = store.takes(for: shot.id).map { take in
                var object: [String: Any] = [
                    "take": take.number, "duration_s": take.durationS,
                    "created_at": ISO8601DateFormatter().string(from: take.createdAt),
                    "kept": decision?.status == "kept" && decision?.take == take.number,
                    "media": take.files.indices.map { mediaPrefix + "t/\(shot.id)/\(take.number)/\($0)" },
                    "files": take.files.compactMap { store.url(forRelative: $0)?.path },
                ]
                if let t = take.transcript { object["transcript"] = t }
                if let e = take.evaluation {
                    object["verdict"] = e.verdict
                    object["score"] = e.score
                    object["summary"] = e.summary
                    object["issues"] = e.issues.map { ["severity": $0.severity, "code": $0.code, "text": $0.text, "fix": $0.fix] }
                    object["strengths"] = e.strengths
                }
                return object
            }
            var object: [String: Any] = [
                "index": index + 1, "id": shot.id, "title": shot.title, "kind": shot.captureKind,
                "script": shot.script ?? "", "actions": shot.actions ?? [], "status": store.status(of: shot.id),
                "existing": existing, "takes": takes,
            ]
            if let v = shot.priority { object["priority"] = v }
            if let v = shot.instruction { object["instruction"] = v }
            if let v = shot.setup { object["setup"] = v }
            if let v = shot.targetDurationS { object["target_duration_s"] = v }
            if let decision {
                var d: [String: Any] = ["status": decision.status]
                if let t = decision.take { d["take"] = t }
                if let c = decision.capture { d["capture"] = c }
                object["decision"] = d
            }
            return object
        }
        let count = { (status: String) in session.decisions.values.filter { $0.status == status }.count }
        return [
            "state": session.state, "tour_id": plan.tourID, "title": plan.title, "language": plan.speechLanguage,
            "folder": store.directory(plan.tourID).path, "plan_path": store.planURL(plan.tourID).path,
            "current_shot": session.currentShotID ?? NSNull(), "page_url": pageURL.absoluteString,
            "kept": count("kept"), "skipped": count("skipped"), "using_existing": count("existing"),
            "recording": ["phase": phase, "shot_id": recorder.shot?.id ?? NSNull(), "elapsed_s": recorder.elapsed,
                          "live_text": String(recorder.liveText.suffix(200)), "hint": recorder.hint],
            "plans": plans, "shots": shots,
        ]
    }

    /// The file behind a media id from `statusObject`: `e/<shot>/<i>/preview|video`
    /// for existing footage, `t/<shot>/<take>/<file>` for a take.
    @MainActor
    static func mediaURL(_ id: String, store: CaptureTourStore = .shared) -> URL? {
        let parts = id.split(separator: "/").map(String.init)
        guard parts.count == 4, let plan = store.plan, let shot = plan.shots.first(where: { $0.id == parts[1] }) else { return nil }
        if parts[0] == "e", let i = Int(parts[2]), let items = shot.existing, items.indices.contains(i) {
            let path = parts[3] == "preview" ? items[i].preview : parts[3] == "video" ? items[i].video : nil
            return store.existingURL(path)
        }
        if parts[0] == "t", let n = Int(parts[2]), let f = Int(parts[3]),
           let take = store.takes(for: shot.id).first(where: { $0.number == n }), take.files.indices.contains(f) {
            return store.url(forRelative: take.files[f])
        }
        return nil
    }

    /// The file to stream for a media id: a take is served from its
    /// web copy (made on demand), everything else as it is.
    @MainActor
    static func playableURL(_ id: String, store: CaptureTourStore = .shared) async -> URL? {
        guard let url = mediaURL(id, store: store) else { return nil }
        guard id.hasPrefix("t/"), ["mov", "m4v"].contains(url.pathExtension.lowercased()) else { return url }
        return await RecordingPlanWebCopy.ensure(url) ?? url
    }

    // MARK: commands from the page (see RecordingPlanDesignMode below for opening)

    @MainActor
    static func perform(_ body: Data, store: CaptureTourStore = .shared, controller: RecordingPlanController = .shared) async -> Reply {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let command = object["command"] as? String else { return json(["error": "command is required"], status: 400) }
        let args = object["args"] as? [String: Any] ?? [:]
        func fail(_ message: String) -> Reply { json(["error": message], status: 422) }
        func lines(_ value: Any?) -> [String]? {
            if let list = value as? [String] { return list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            if let text = value as? String {
                return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
            return nil
        }
        if command == "open_plan" {
            guard let id = args["tour_id"] as? String else { return fail("tour_id is required") }
            do { try store.open(tourID: id, notify: false) } catch { return fail(error.localizedDescription) }
            return json(["ok": true, "status": statusObject(store: store, controller: controller)])
        }
        guard var plan = store.plan else { return fail("No recording plan is open") }
        let shotID = args["shot_id"] as? String
        let shot = shotID.flatMap { id in plan.shots.first { $0.id == id } }
        let takeNumber = (args["take"] as? NSNumber)?.intValue
        var extra: [String: Any] = [:]
        switch command {
        case "select":
            guard let shot else { return fail("Unknown shot_id") }
            store.select(shot.id)
        case "update_title":
            guard let title = args["title"] as? String, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return fail("title is required") }
            store.updateTitle(title)
        case "update_shot":
            guard var edited = shot else { return fail("Unknown shot_id") }
            if let v = args["title"] as? String, !v.trimmingCharacters(in: .whitespaces).isEmpty { edited.title = v }
            if let v = args["kind"] as? String {
                guard CaptureShot.kinds.contains(v) else { return fail("kind must be screen, camera, screen_camera or voice") }
                edited.kind = v
            }
            if args.keys.contains("script") { let l = lines(args["script"]) ?? []; edited.script = l.isEmpty ? nil : l.joined(separator: "\n") }
            if args.keys.contains("actions") { let l = lines(args["actions"]) ?? []; edited.actions = l.isEmpty ? nil : l }
            if args.keys.contains("setup") { let v = (args["setup"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines); edited.setup = v.isEmpty ? nil : v }
            if args.keys.contains("target_duration_s") {
                let v = (args["target_duration_s"] as? NSNumber)?.doubleValue ?? 0
                guard v >= 0, v <= 1800 else { return fail("target_duration_s must be 0-1800") }
                edited.targetDurationS = v > 0 ? v : nil
            }
            guard let index = plan.shots.firstIndex(where: { $0.id == edited.id }) else { return fail("Unknown shot_id") }
            plan.shots[index] = edited
            do { try store.replacePlan(plan) } catch { return fail(error.localizedDescription) }
        case "add_shot":
            extra["shot_id"] = store.addShot(after: shotID) ?? NSNull()
        case "delete_shot":
            guard let shot else { return fail("Unknown shot_id") }
            guard plan.shots.count > 1 else { return fail("A plan keeps at least one shot") }
            store.deleteShot(shot.id)
        case "move_shot":
            guard let shot, let from = plan.shots.firstIndex(where: { $0.id == shot.id }),
                  let to = (args["to"] as? NSNumber)?.intValue, to >= 0, to < plan.shots.count else { return fail("shot_id and to (0-based index) are required") }
            store.moveShots(from: IndexSet(integer: from), to: to > from ? to + 1 : to)
        case "use_existing":
            guard let shot, shot.existing?.contains(where: \.hasFootage) == true else { return fail("This shot has no existing footage") }
            store.useExisting(shotID: shot.id, capture: args["capture"] as? String ?? shot.existing?.first(where: \.hasFootage)?.captureID)
        case "keep":
            guard let shot, let takeNumber, store.takes(for: shot.id).contains(where: { $0.number == takeNumber }) else { return fail("Unknown shot_id or take") }
            store.keep(shotID: shot.id, take: takeNumber, advance: false)
        case "skip":
            guard let shot else { return fail("Unknown shot_id") }
            store.skip(shotID: shot.id)
        case "reopen":
            guard let shot else { return fail("Unknown shot_id") }
            store.reopen(shotID: shot.id)
        case "record":
            guard let shot else { return fail("Unknown shot_id") }
            guard !controller.recorder.isBusy else { return fail("A take is already being recorded") }
            if store.session?.decisions[shot.id] != nil { store.reopen(shotID: shot.id) }
            controller.record(shot.id)
        case "reevaluate":
            guard let shot, let takeNumber else { return fail("shot_id and take are required") }
            guard await store.reevaluate(shotID: shot.id, take: takeNumber) != nil else { return fail("Unknown take") }
        case "reveal":
            guard let shot else { return fail("Unknown shot_id") }
            let urls = store.takes(for: shot.id).flatMap { $0.files.compactMap { store.url(forRelative: $0) } }
                + (shot.existing ?? []).flatMap { [store.existingURL($0.preview), store.existingURL($0.video)].compactMap { $0 } }
            let present = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            if present.isEmpty { controller.revealFolder() } else { NSWorkspace.shared.activateFileViewerSelecting(present) }
        default:
            return fail("Unknown command \(command)")
        }
        var reply: [String: Any] = ["ok": true, "status": statusObject(store: store, controller: controller)]
        reply.merge(extra) { _, new in new }
        return json(reply)
    }
}

/// Opens the plan page the recommended way: WebHelm Design Mode, the page in
/// a managed WebHelm Session tab split beside the owner's focused Chrome tab
/// (usually their agent). The Session is reused while it lives. Falls back to
/// opening the page in the default browser when WebHelm is missing or Design
/// Mode cannot start (for example Chrome is not the focused app).
enum RecordingPlanDesignMode {
    private static let sessionKey = "NeoRecordingPlanWebHelmSession"

    /// `key` keeps one WebHelm Session per Neo 小程序 (the recording plan's by default).
    static func open(_ url: URL, sessionKey key: String? = nil) {
        let key = key ?? sessionKey
        Task.detached(priority: .userInitiated) {
            let entered = enter(url, sessionKey: key)
            if !entered { await MainActor.run { _ = NSWorkspace.shared.open(url) } }
        }
    }

    private static func webhelm() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/webhelm", "/opt/homebrew/bin/webhelm", "/usr/local/bin/webhelm"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs webhelm and returns its JSON output, or nil on failure.
    private static func run(_ cli: String, _ arguments: [String], timeout: TimeInterval = 45) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", env["PATH"] ?? ""].joined(separator: ":")
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        var data = Data()
        let reader = DispatchQueue(label: "neo.recording-plan.webhelm")
        let done = DispatchSemaphore(value: 0)
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if process.isRunning { process.terminate(); return nil }
        _ = done.wait(timeout: .now() + 2)
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("{") }),
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        return object
    }

    private static func exec(_ cli: String, session: String, code: String) -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("neo-rp-\(UUID().uuidString).js")
        guard (try? Data(code.utf8).write(to: file)) != nil else { return false }
        defer { try? FileManager.default.removeItem(at: file) }
        guard let result = run(cli, ["session", "exec", session, "--code-file", file.path]) else { return false }
        return result["ok"] as? Bool == true && result["error"] == nil
    }

    static func enter(_ url: URL, sessionKey key: String? = nil) -> Bool {
        let key = key ?? sessionKey
        guard let cli = webhelm() else { return false }
        let target = url.absoluteString
        let code = """
        const here = await js('location.href');
        if (!String(here).startsWith(\(String(reflecting: target)))) { await js('location.href = ' + JSON.stringify(\(String(reflecting: target)))); await sleep(1500); }
        await helpers.design_mode.enter();
        console.log('design-mode');
        """
        if let saved = UserDefaults.standard.string(forKey: key), exec(cli, session: saved, code: code) { return true }
        guard let started = run(cli, ["session", "start", "--url", target]),
              let session = started["session_id"] as? String else { return false }
        UserDefaults.standard.set(session, forKey: key)
        Thread.sleep(forTimeInterval: 1.5)
        return exec(cli, session: session, code: code)
    }
}


/// Screen and camera takes are MOV files with their index (moov) at the end,
/// which Chrome cannot start playing over the site. A passthrough MP4 copy
/// with the index first (`take-<n>.web.mp4`, no re-encode) sits beside each
/// take for the page; the take itself stays the original source.
@MainActor
enum RecordingPlanWebCopy {
    private static var running: [String: Task<Bool, Never>] = [:]

    nonisolated static func copyURL(for original: URL) -> URL {
        original.deletingPathExtension().appendingPathExtension("web.mp4")
    }

    nonisolated static func ready(_ original: URL) -> URL? {
        let copy = copyURL(for: original)
        let fm = FileManager.default
        guard let a = (try? fm.attributesOfItem(atPath: original.path))?[.modificationDate] as? Date,
              let b = (try? fm.attributesOfItem(atPath: copy.path))?[.modificationDate] as? Date, b >= a else { return nil }
        return copy
    }

    /// The web copy, made now if needed; nil when the export fails.
    static func ensure(_ original: URL) async -> URL? {
        if let copy = ready(original) { return copy }
        let key = original.path
        let task = running[key] ?? Task.detached(priority: .userInitiated) { await export(original) }
        running[key] = task
        let ok = await task.value
        running[key] = nil
        return ok ? ready(original) : nil
    }

    private final class Box: @unchecked Sendable { let session: AVAssetExportSession; init(_ s: AVAssetExportSession) { session = s } }

    nonisolated private static func export(_ original: URL) async -> Bool {
        let copy = copyURL(for: original)
        let temp = copy.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).web.mp4")
        let asset = AVURLAsset(url: original)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return false }
        session.outputURL = temp
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        let box = Box(session)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            box.session.exportAsynchronously { done.resume() }
        }
        guard box.session.status == .completed else { try? FileManager.default.removeItem(at: temp); return false }
        try? FileManager.default.removeItem(at: copy)
        do { try FileManager.default.moveItem(at: temp, to: copy) } catch { return false }
        return true
    }
}
