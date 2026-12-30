import AVFoundation
import AppKit
import Foundation

/// The digital-human playground (数字人 Playground): the same footage and
/// voice tried with several talking-head methods, the results side by side
/// with speed, cost and the owner's ratings, so the best plan is picked on
/// evidence. Neo.app keeps the native part: the source files on this Mac,
/// starting and watching each method's command and the run folders. The
/// workshop is the page `DigitalHumanSite` serves.
///
/// Methods come from `DigitalHumanMethods.json` (bundled). A method with an
/// `argv` runs here as a child process; a method without one is an external
/// service whose result the owner or an agent imports by path. No model runs
/// on this Mac: every runnable method calls a remote service (HF Jobs through
/// `neo compute`, Kaggle, Alibaba Bailian through `bl`).
struct DigitalHumanMethod: Codable, Equatable {
    var id: String
    var name: String
    var family: String            // lip_sync (keeps the original frames) | regenerate (redraws the picture) | external
    var provider: String
    var runsOn: String
    var free: Bool
    var usdPerOutputSecond: Double
    var usdPerInputVideoSecond: Double?
    var inputVideoBilledMaxS: Double?
    var estWallSPerOutputS: Double?
    var estWallFixedS: Double?
    var maxVoiceS: Double?
    var keepsBackground: Bool
    var needs: [String]
    var pros: [String]
    var cons: [String]
    var argv: [String]?
    var note: String?

    var ownerEngine: String? {
        guard provider == "worknode-personal", family == "lip_sync", free,
              argv == nil, needs == ["video", "voice"],
              id.range(of: "^personal-[a-z0-9-]{1,48}$", options: .regularExpression) != nil else { return nil }
        return id
    }
    var worknodeComposite: Bool {
        (["gnm-v4-worknode", "gnm-maya-worknode"].contains(id) && provider == "worknode" && family == "lip_sync") || ownerEngine != nil
    }
    var runnable: Bool { worknodeComposite || argv?.isEmpty == false }

    /// Estimated USD for a run whose voice lasts `voiceS` and video `videoS`.
    func estimate(voiceS: Double?, videoS: Double?) -> Double {
        guard !free else { return 0 }
        var usd = usdPerOutputSecond * (voiceS ?? 0)
        if let perInput = usdPerInputVideoSecond, let videoS {
            usd += perInput * min(videoS, inputVideoBilledMaxS ?? videoS)
        }
        return (usd * 1000).rounded() / 1000
    }

    func estimateWall(voiceS: Double?) -> Double? {
        guard estWallSPerOutputS != nil || estWallFixedS != nil else { return nil }
        return (estWallFixedS ?? 0) + (estWallSPerOutputS ?? 0) * (voiceS ?? 0)
    }
}

struct DigitalHumanSource: Codable, Equatable {
    var id: String
    var kind: String              // video | voice | image | model
    var label: String
    var path: String
    var durationS: Double?
    var note: String?
}

struct DigitalHumanRatings: Codable, Equatable {
    var lipSync: Int?
    var realism: Int?
    var identity: Int?
    var background: Int?
    var overall: Int?

    var mean: Double? {
        let values = [lipSync, realism, identity, background].compactMap { $0 }
        if let overall { return Double(overall) }
        return values.isEmpty ? nil : Double(values.reduce(0, +)) / Double(values.count)
    }
}

struct DigitalHumanRun: Codable, Equatable {
    var id: String
    var method: String
    var methodName: String?
    var video: String?
    var voice: String?
    var prompt: String?
    var status: String            // running | done | failed | cancelled
    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var wallS: Double?
    var gpuS: Double?
    var costUsd: Double?
    var costNote: String?
    var output: String?
    var outputDurationS: Double?
    var imported: Bool?
    var ratings: DigitalHumanRatings = DigitalHumanRatings()
    var notes: String?
    var error: String?

    var usdPerMinute: Double? {
        guard let costUsd, let outputDurationS, outputDurationS > 0 else { return nil }
        return (costUsd / outputDurationS * 60 * 1000).rounded() / 1000
    }
}

struct DigitalHumanLabFile: Codable, Equatable {
    var version = 1
    var sources: [DigitalHumanSource] = []
    var runs: [DigitalHumanRun] = []
}

enum DigitalHumanError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

@MainActor
final class DigitalHumanLab {
    static let shared = DigitalHumanLab()

    static let mediaExtensions: [String: String] = [
        "mp4": "video", "mov": "video", "m4v": "video", "webm": "video",
        "wav": "voice", "mp3": "voice", "m4a": "voice", "aac": "voice", "flac": "voice",
        "png": "image", "jpg": "image", "jpeg": "image", "webp": "image",
        "glb": "model",
    ]

    let directory: URL
    private(set) var methods: [DigitalHumanMethod]
    private(set) var lab: DigitalHumanLabFile
    private var processes: [String: Process] = [:]
    private var remoteTasks: [String: Task<Void, Never>] = [:]
    private let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase; e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; d.dateDecodingStrategy = .iso8601; return d
    }()

    init(directory: URL = NeoYPaths.supportDirectory.appendingPathComponent("digital-human", isDirectory: true),
         methods: [DigitalHumanMethod]? = nil) {
        self.directory = directory
        self.methods = methods ?? Self.bundledMethods() + Self.ownerMethods(directory: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent("lab.json")
        lab = (try? Data(contentsOf: url)).flatMap { try? Self.decoder.decode(DigitalHumanLabFile.self, from: $0) } ?? DigitalHumanLabFile()
        // A run that was going when Neo.app stopped has no process to watch any more.
        var changed = false
        for i in lab.runs.indices where lab.runs[i].status == "running" {
            lab.runs[i].status = "failed"; lab.runs[i].error = "Neo.app 重启时这次运行中断了"; changed = true
        }
        if changed { save() }
    }

    static func bundledMethods() -> [DigitalHumanMethod] {
        guard let url = Bundle.main.url(forResource: "DigitalHumanMethods", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return decodeMethods(data)
    }

    /// Optional methods are authored locally by the owner, not downloaded or
    /// distributed with Neo. They can invoke only fixed paired-node runner IDs.
    static func ownerMethods(directory: URL) -> [DigitalHumanMethod] {
        let file = directory.appendingPathComponent("owner-methods.json")
        guard let attr = try? FileManager.default.attributesOfItem(atPath: file.path),
              attr[.type] as? FileAttributeType == .typeRegular,
              let permission = attr[.posixPermissions] as? NSNumber, permission.intValue & 0o077 == 0,
              let size = attr[.size] as? NSNumber, size.intValue <= 65_536,
              let data = try? Data(contentsOf: file) else { return [] }
        var seen = Set<String>()
        return decodeMethods(data).filter { method in
            guard method.ownerEngine != nil, !method.name.isEmpty, method.name.count <= 100,
                  method.maxVoiceS.map({ $0 > 0 && $0 <= 120 }) ?? false,
                  seen.insert(method.id).inserted else { return false }
            return true
        }
    }

    static func decodeMethods(_ data: Data) -> [DigitalHumanMethod] {
        struct File: Codable { var methods: [DigitalHumanMethod] }
        return (try? decoder.decode(File.self, from: data))?.methods ?? []
    }

    func method(_ id: String) -> DigitalHumanMethod? { methods.first { $0.id == id } }
    func source(_ id: String?) -> DigitalHumanSource? { id.flatMap { id in lab.sources.first { $0.id == id } } }
    func run(_ id: String?) -> DigitalHumanRun? { id.flatMap { id in lab.runs.first { $0.id == id } } }
    func runDirectory(_ id: String) -> URL { directory.appendingPathComponent("runs/\(id)", isDirectory: true) }

    func save() {
        guard let data = try? encoder.encode(lab) else { return }
        let url = directory.appendingPathComponent("lab.json")
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func newID(_ prefix: String) -> String {
        let f = DateFormatter(); f.dateFormat = "MMdd-HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        return "\(prefix)-\(f.string(from: Date()))-\(UUID().uuidString.prefix(4).lowercased())"
    }

    /// A media file on this Mac, checked by extension and kind.
    static func checkedMedia(_ path: String, kind: String? = nil) throws -> (URL, String) {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw DigitalHumanError.message("要用这台 Mac 上的完整路径") }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw DigitalHumanError.message("找不到文件 \(url.path)")
        }
        guard let found = mediaExtensions[url.pathExtension.lowercased()] else {
            throw DigitalHumanError.message("只支持视频、音频、图片和 GLB 3D 模型")
        }
        if let kind, kind != found { throw DigitalHumanError.message("这个文件是\(found)，不是\(kind)") }
        if found == "model" {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            guard (28...NeoSpriteModelAsset.maxBytes).contains(size),
                  let bytes = try? Data(contentsOf: url),
                  (try? NeoSpriteModelAsset(sha256: NeoSpriteModelAsset.digest(bytes), glb: bytes).inspect()) != nil
            else { throw DigitalHumanError.message("无效或不支持的 GLB 模型（最大 24 MiB）") }
        }
        return (url, found)
    }

    static func duration(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        let loaded: CMTime?
        if #available(macOS 12.0, *) { loaded = try? await asset.load(.duration) } else { loaded = asset.duration }
        guard let time = loaded, time.isNumeric else { return nil }
        let s = CMTimeGetSeconds(time)
        return s.isFinite && s > 0 ? (s * 100).rounded() / 100 : nil
    }

    // MARK: sources

    @discardableResult
    func addSource(path: String, kind: String?, label: String?, note: String? = nil) async throws -> DigitalHumanSource {
        let (url, found) = try Self.checkedMedia(path, kind: kind)
        if let existing = lab.sources.first(where: { $0.path == url.path }) { return existing }
        let item = DigitalHumanSource(id: Self.newID(found == "voice" ? "a" : found == "image" ? "i" : found == "model" ? "m" : "v"), kind: found,
                                      label: (label?.isEmpty == false ? label! : url.lastPathComponent),
                                      path: url.path, durationS: ["image", "model"].contains(found) ? nil : await Self.duration(url), note: note)
        lab.sources.append(item)
        save()
        return item
    }

    func removeSource(_ id: String) throws {
        guard lab.sources.contains(where: { $0.id == id }) else { throw DigitalHumanError.message("没有这个素材") }
        if lab.runs.contains(where: { $0.status == "running" && ($0.video == id || $0.voice == id) }) {
            throw DigitalHumanError.message("有运行正在用这个素材")
        }
        lab.sources.removeAll { $0.id == id }
        save()
    }

    // MARK: runs

    func estimate(method: DigitalHumanMethod, video: String?, voice: String?) -> Double {
        method.estimate(voiceS: source(voice)?.durationS, videoS: source(video)?.durationS)
    }

    /// Starts a runnable method. A paid method needs `confirmUSD` at least the
    /// estimate, so a page click or an agent call states the spend it agrees to.
    @discardableResult
    func start(method id: String, video: String?, voice: String?, prompt: String?, confirmUSD: Double?) throws -> DigitalHumanRun {
        guard let method = self.method(id) else { throw DigitalHumanError.message("没有这个方案") }
        guard method.runnable else { throw DigitalHumanError.message("\(method.name) 是外部服务：在那边做好后用「导入结果」放进来") }
        let videoSource = source(video), voiceSource = source(voice)
        if method.needs.contains("video"), videoSource?.kind != "video" && videoSource?.kind != "image" { throw DigitalHumanError.message("先选一段视频素材") }
        if method.needs.contains("voice"), voiceSource?.kind != "voice" { throw DigitalHumanError.message("先选一段声音素材") }
        let text = (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if method.needs.contains("prompt"), text.isEmpty { throw DigitalHumanError.message("这个方案要一句画面描述") }
        if let max = method.maxVoiceS, let d = voiceSource?.durationS, d > max + 0.5 {
            throw DigitalHumanError.message("\(method.name) 一次最多 \(Int(max)) 秒声音，这段有 \(Int(d.rounded())) 秒")
        }
        if method.id == "videoretalk-bailian", lab.runs.contains(where: {
            $0.method == method.id && $0.status == "running" && $0.video == video && $0.voice == voice
        }) {
            throw DigitalHumanError.message("相同素材的 VideoRetalk 正在运行，勿重复提交")
        }
        let estimate = estimate(method: method, video: video, voice: voice)
        if estimate > 0, (confirmUSD ?? 0) + 0.0005 < estimate {
            throw DigitalHumanError.message(String(format: "这次估计花 $%.3f，要带上 confirm_cost_usd 确认", estimate))
        }
        if method.worknodeComposite {
            guard remoteTasks.isEmpty else { throw DigitalHumanError.message("GNM Worknode 已有运行进行中") }
            guard let v = videoSource, v.kind == "video", let a = voiceSource, a.kind == "voice" else {
                throw DigitalHumanError.message("GNM 需要原视频和目标声音")
            }
            guard let vd = v.durationS, vd > 0, vd <= 60, let ad = a.durationS, ad > 0, ad <= 120 else {
                throw DigitalHumanError.message("GNM 参考视频须不超过60秒，声音不超过120秒")
            }
            let (vu, _) = try Self.checkedMedia(v.path, kind: "video")
            let (au, _) = try Self.checkedMedia(a.path, kind: "voice")
            guard let engine = Bundle.main.url(forResource: "neo-dh-gnm-composite", withExtension: "py"),
                  let supervisor = Bundle.main.url(forResource: "neo-dh-gnm-job", withExtension: "py") else {
                throw DigitalHumanError.message("GNM Worknode engine not bundled")
            }
            let runID = Self.newID("r"), dir = runDirectory(runID)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let out = dir.appendingPathComponent("result.mp4"), log = dir.appendingPathComponent("run.log")
            var run = DigitalHumanRun(id: runID, method: method.id, methodName: method.name, video: v.id, voice: a.id,
                                      status: "running", createdAt: Date(), startedAt: Date())
            run.costUsd = 0; run.costNote = "Worknode 本地计算"; run.output = out.path
            lab.runs.insert(run, at: 0); save()
            remoteTasks[runID] = Task { @MainActor [weak self] in
                var code: Int32 = 0
                do {
                    let report = try await DigitalHumanRemoteRunner().run(id: runID, video: vu, voice: au, output: out, engine: engine, supervisor: supervisor, maya: method.id == "gnm-maya-worknode", ownerEngine: method.ownerEngine)
                    try Data(report.utf8).write(to: log, options: .atomic)
                } catch {
                    code = 1
                    try? Data(error.localizedDescription.utf8).write(to: log, options: .atomic)
                }
                self?.remoteTasks[runID] = nil
                await self?.finish(runID, code: code, killed: Task.isCancelled)
            }
            return run
        }
        guard let argv = method.argv, !argv.isEmpty else { throw DigitalHumanError.message("缺少运行命令") }
        let runID = Self.newID("r")
        let dir = runDirectory(runID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let out = dir.appendingPathComponent("result.mp4")
        let promptFile = dir.appendingPathComponent("prompt.txt")
        try Data(text.utf8).write(to: promptFile)
        let values: [String: String] = [
            "{video}": videoSource?.path ?? "", "{voice}": voiceSource?.path ?? "", "{out}": out.path,
            "{run_dir}": dir.path, "{prompt}": text, "{prompt_file}": promptFile.path,
            "{scripts}": Bundle.main.resourceURL?.path ?? "",
            "{budget_usd}": String(format: "%.2f", max(0.5, estimate * 3)),
        ]
        let arguments = argv.map { arg in values.reduce(arg) { $0.replacingOccurrences(of: $1.key, with: $1.value) } }
        let log = dir.appendingPathComponent("run.log")
        FileManager.default.createFile(atPath: log.path, contents: Data((arguments.joined(separator: " ") + "\n").utf8),
                                       attributes: [.posixPermissions: 0o600])
        var run = DigitalHumanRun(id: runID, method: method.id, methodName: method.name, video: videoSource?.id, voice: voiceSource?.id,
                                  prompt: text.isEmpty ? nil : text, status: "running", createdAt: Date(), startedAt: Date())
        run.costUsd = estimate > 0 ? estimate : (method.free ? 0 : nil)
        run.costNote = method.free ? "免费额度" : "估算"
        run.output = out.path
        try launchProcess(runID: runID, directory: dir, log: log, arguments: arguments)
        lab.runs.insert(run, at: 0)
        save()
        return run
    }

    private func launchProcess(runID: String, directory dir: URL, log: URL, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "\(home)/.cargo/bin", "\(home)/.neo/bin", "/opt/homebrew/bin", "/usr/local/bin",
                       "/usr/bin", "/bin", env["PATH"] ?? ""].joined(separator: ":")
        env["NEO_DH_RUN_DIR"] = dir.path
        process.environment = env
        let handle = try FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { [weak self] p in
            let code = p.terminationStatus, reason = p.terminationReason
            try? handle.close()
            Task { @MainActor in await self?.finish(runID, code: code, killed: reason == .uncaughtSignal) }
        }
        do { try process.run() } catch { try? handle.close(); throw error }
        processes[runID] = process
    }

    /// A browser may resume only the recorded task in an existing failed
    /// VideoRetalk run; no input media is prepared/uploaded on this path.
    func canResumeVideoRetalk(_ r: DigitalHumanRun) -> Bool {
        guard r.method == "videoretalk-bailian", ["failed", "cancelled"].contains(r.status), processes[r.id] == nil,
              r.id.range(of: "^r-[0-9]{4}-[0-9]{6}-[0-9a-f]{4}$", options: .regularExpression) != nil,
              r.imported != true else { return false }
        let file = runDirectory(r.id).appendingPathComponent("videoretalk-receipt.json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
              let size = attrs[.size] as? NSNumber, (1...4096).contains(size.intValue),
              let data = try? Data(contentsOf: file),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let task = value["task_id"] as? String, UUID(uuidString: task) != nil,
              let state = value["state"] as? String, ["submitted", "PENDING", "RUNNING", "SUCCEEDED"].contains(state)
        else { return false }
        return true
    }

    func resumeVideoRetalk(_ id: String) throws {
        guard let index = lab.runs.firstIndex(where: { $0.id == id }),
              canResumeVideoRetalk(lab.runs[index]) else {
            throw DigitalHumanError.message("没有可恢复的 VideoRetalk 任务；不会重新提交付费请求")
        }
        guard let script = Bundle.main.url(forResource: "neo-dh-videoretalk", withExtension: "py") else {
            throw DigitalHumanError.message("缺少 VideoRetalk 恢复脚本")
        }
        let dir = runDirectory(id), out = dir.appendingPathComponent("result.mp4")
        let log = dir.appendingPathComponent("run.log")
        try launchProcess(runID: id, directory: dir, log: log, arguments: ["python3", script.path, dir.path, out.path, "--resume-only"])
        var run = lab.runs[index]
        run.status = "running"; run.error = nil; run.finishedAt = nil
        run.output = out.path
        lab.runs[index] = run
        save()
    }

    private func finish(_ id: String, code: Int32, killed: Bool) async {
        processes[id] = nil
        guard let index = lab.runs.firstIndex(where: { $0.id == id }) else { return }
        var run = lab.runs[index]
        let end = Date()
        run.finishedAt = end
        if let start = run.startedAt { run.wallS = (end.timeIntervalSince(start) * 10).rounded() / 10 }
        let dir = runDirectory(id)
        if let text = try? String(contentsOf: dir.appendingPathComponent("gpu_seconds.txt"), encoding: .utf8),
           let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) { run.gpuS = value }
        let out = URL(fileURLWithPath: run.output ?? dir.appendingPathComponent("result.mp4").path)
        let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.intValue ?? 0
        if run.status == "cancelled" {
            // keep cancelled
        } else if code == 0, size > 0 {
            run.status = "done"
            run.outputDurationS = await Self.duration(out)
            if let m = method(run.method), !m.free, run.costNote == "估算" {
                let voiceS = run.outputDurationS ?? source(run.voice)?.durationS
                run.costUsd = m.estimate(voiceS: voiceS, videoS: source(run.video)?.durationS)
                if m.provider == "hf", let wall = run.wallS { run.gpuS = run.gpuS ?? wall }
            }
        } else {
            run.status = "failed"
            run.error = killed ? "进程被中止" : Self.tail(dir.appendingPathComponent("run.log"))
            if let m = method(run.method), m.provider != "hf" && m.provider != "bailian" { run.costUsd = 0 }
        }
        lab.runs[index] = run
        save()
    }

    static func tail(_ url: URL, lines: Int = 6) -> String {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return "运行失败" }
        let last = text.split(whereSeparator: \.isNewline).suffix(lines).joined(separator: "\n")
        return String(last.suffix(800))
    }

    func cancel(_ id: String) throws {
        guard let index = lab.runs.firstIndex(where: { $0.id == id }), lab.runs[index].status == "running" else {
            throw DigitalHumanError.message("这次运行不在进行中")
        }
        lab.runs[index].status = "cancelled"
        save()
        remoteTasks[id]?.cancel()
        processes[id]?.interrupt()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if let p = self?.processes[id], p.isRunning { p.terminate() }
        }
    }

    @discardableResult
    func importResult(path: String, method: String?, label: String?, video: String?, voice: String?,
                      costUSD: Double?, wallS: Double?, notes: String?) async throws -> DigitalHumanRun {
        let (url, kind) = try Self.checkedMedia(path, kind: "video")
        _ = kind
        let known = method.flatMap { self.method($0) }
        var run = DigitalHumanRun(id: Self.newID("r"), method: known?.id ?? "external",
                                  methodName: (label?.isEmpty == false ? label : nil) ?? known?.name ?? "外部结果",
                                  video: source(video)?.id, voice: source(voice)?.id, status: "done", createdAt: Date())
        run.output = url.path
        run.imported = true
        run.outputDurationS = await Self.duration(url)
        run.wallS = wallS
        run.costUsd = costUSD
        run.costNote = costUSD == nil ? nil : "导入时填写"
        run.notes = notes
        lab.runs.insert(run, at: 0)
        save()
        return run
    }

    func rate(_ id: String, ratings: [String: Int?], notes: String?) throws {
        guard let index = lab.runs.firstIndex(where: { $0.id == id }) else { throw DigitalHumanError.message("没有这次运行") }
        var r = lab.runs[index].ratings
        for (key, value) in ratings {
            if let value, !(1...5).contains(value) { throw DigitalHumanError.message("分数是 1 到 5") }
            switch key {
            case "lip_sync": r.lipSync = value
            case "realism": r.realism = value
            case "identity": r.identity = value
            case "background": r.background = value
            case "overall": r.overall = value
            default: break
            }
        }
        lab.runs[index].ratings = r
        if let notes { lab.runs[index].notes = notes.isEmpty ? nil : notes }
        save()
    }

    func deleteRun(_ id: String) throws {
        guard let run = run(id) else { throw DigitalHumanError.message("没有这次运行") }
        guard run.status != "running" else { throw DigitalHumanError.message("先停下这次运行") }
        lab.runs.removeAll { $0.id == id }
        save()
        // Only the run folder Neo made is removed; an imported file stays where it is.
        let dir = runDirectory(id)
        if FileManager.default.fileExists(atPath: dir.path) { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }
    }

    func mediaURL(_ id: String) -> URL? {
        let parts = id.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0] == "s", let s = source(parts[1]) { return URL(fileURLWithPath: s.path) }
        if parts[0] == "r", let r = run(parts[1]), r.status == "done", let out = r.output { return URL(fileURLWithPath: out) }
        return nil
    }

    func logText(_ id: String) -> String? {
        guard run(id) != nil else { return nil }
        guard let text = try? String(contentsOf: runDirectory(id).appendingPathComponent("run.log"), encoding: .utf8) else { return nil }
        return String(text.suffix(4000))
    }

    /// Best by rating, and best value among the runs rated at least 3.5.
    func summary() -> [String: Any] {
        let rated = lab.runs.filter { $0.status == "done" && $0.ratings.mean != nil }
        var out: [String: Any] = ["rated": rated.count, "done": lab.runs.filter { $0.status == "done" }.count]
        if let best = rated.max(by: { ($0.ratings.mean!, -($0.usdPerMinute ?? 99)) < ($1.ratings.mean!, -($1.usdPerMinute ?? 99)) }) {
            out["best_quality"] = best.id
        }
        let good = rated.filter { $0.ratings.mean! >= 3.5 && $0.usdPerMinute != nil }
        if let value = good.min(by: { ($0.usdPerMinute!, -$0.ratings.mean!) < ($1.usdPerMinute!, -$1.ratings.mean!) }) {
            out["best_value"] = value.id
        }
        return out
    }
}
