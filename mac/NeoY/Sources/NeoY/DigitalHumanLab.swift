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
        let seconds = id == "happywan-r2v" ? max(2, ceil(voiceS ?? 0)) : (voiceS ?? 0)
        var usd = usdPerOutputSecond * seconds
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
    var budgetUsd: Double?
    var estimatedUsd: Double?
    var requestId: String?
    var expectedVoiceS: Double?
    var localAttempt: String?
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
    var deletedRequestIds: [String]?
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
    private var recoveryTasks: [String: Task<Void, Never>] = [:]
    private(set) var storageError: String?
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
        do {
            lab = FileManager.default.fileExists(atPath: url.path)
                ? try Self.decoder.decode(DigitalHumanLabFile.self, from: Data(contentsOf: url))
                : DigitalHumanLabFile()
        } catch {
            lab = DigitalHumanLabFile()
            storageError = "运行记录无法读取；为避免重复生成已禁止修改，请先恢复记录文件。"
        }
        // Recover only exact known attempts. Never re-launch a provider job on restart.
        for run in lab.runs where ["running", "stopping"].contains(run.status) {
            if run.localAttempt != nil {
                monitor(run.id)
            } else if hasWorknodeReceipt(run) && run.status == "running" {
                startWorknodeRecovery(run.id)
            } else {
                update(run.id) { $0.status = "interrupted"; $0.error = "Neo.app 重启，旧任务未确认结束；不要重复付费提交。若已保存任务回执，可恢复取回。" }
            }
        }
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

    func requireWritable() throws {
        if let storageError { throw DigitalHumanError.message(storageError) }
    }

    private func persist() throws {
        try requireWritable()
        let data = try encoder.encode(lab)
        let url = directory.appendingPathComponent("lab.json")
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func admit(_ r: DigitalHumanRun) throws {
        lab.runs.insert(r, at: 0)
        do { try persist() } catch {
            lab.runs.removeAll { $0.id == r.id }
            throw DigitalHumanError.message("未能保存运行回执，因此没有启动生成。")
        }
    }

    func save() {
        do { try persist() } catch { storageError = "运行记录无法保存；为避免重复生成已禁止修改，请先检查存储。" }
    }

    private func update(_ id: String, _ edit: (inout DigitalHumanRun) -> Void) {
        guard let index = lab.runs.firstIndex(where: { $0.id == id }) else { return }
        edit(&lab.runs[index]); save()
    }

    private func busy(_ r: DigitalHumanRun) -> Bool {
        ["running", "stopping"].contains(r.status) || processes[r.id] != nil || remoteTasks[r.id] != nil || recoveryTasks[r.id] != nil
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

    /// Verify an actual local asset and requested stream; extension alone is not evidence.
    static func inspect(_ url: URL, video: Bool, audio: Bool) async throws -> Double {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let bytes = attrs[.size] as? NSNumber, bytes.int64Value > 0 else {
            throw DigitalHumanError.message("素材或成品不是有效文件")
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let time: CMTime
        let videos: [AVAssetTrack], audios: [AVAssetTrack]
        if #available(macOS 12.0, *) {
            time = try await asset.load(.duration)
            videos = try await asset.loadTracks(withMediaType: .video)
            audios = try await asset.loadTracks(withMediaType: .audio)
        } else {
            time = asset.duration; videos = asset.tracks(withMediaType: .video); audios = asset.tracks(withMediaType: .audio)
        }
        let length = time.seconds
        guard length.isFinite, length > 0,
              (!video || !videos.isEmpty), (!audio || !audios.isEmpty) else {
            throw DigitalHumanError.message("缺少有效时长、视频轨或音频轨")
        }
        if video && audio {
            // Validate both streams' temporal extent; container duration alone
            // would mark silent, truncated audio as a successful lip-sync.
            let vt: CMTimeRange, at: CMTimeRange
            if #available(macOS 12.0, *) {
                vt = try await videos[0].load(.timeRange); at = try await audios[0].load(.timeRange)
            } else {
                vt = videos[0].timeRange; at = audios[0].timeRange
            }
            guard vt.duration.seconds.isFinite, at.duration.seconds.isFinite,
                  vt.duration.seconds >= length - 0.25, at.duration.seconds >= length - 0.25 else {
                throw DigitalHumanError.message("成品音轨或视频轨不完整")
            }
        }
        return (length * 100).rounded() / 100
    }

    // MARK: sources

    @discardableResult
    func addSource(path: String, kind: String?, label: String?, note: String? = nil) async throws -> DigitalHumanSource {
        try requireWritable()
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
        try requireWritable()
        guard lab.sources.contains(where: { $0.id == id }) else { throw DigitalHumanError.message("没有这个素材") }
        if lab.runs.contains(where: { busy($0) && ($0.video == id || $0.voice == id) }) {
            throw DigitalHumanError.message("有运行正在用这个素材")
        }
        lab.sources.removeAll { $0.id == id }
        save()
    }

    // MARK: runs

    func estimate(method: DigitalHumanMethod, video: String?, voice: String?) -> Double {
        method.estimate(voiceS: source(voice)?.durationS, videoS: source(video)?.kind == "image" ? 5 : source(video)?.durationS)
    }

    /// Starts a runnable method. A paid method needs `confirmUSD` at least the
    /// estimate, so a page click or an agent call states the spend it agrees to.
    @discardableResult
    func start(method id: String, video: String?, voice: String?, prompt: String?, confirmUSD: Double?, requestID: String? = nil) async throws -> DigitalHumanRun {
        try requireWritable()
        if let requestID, UUID(uuidString: requestID) == nil { throw DigitalHumanError.message("无效的提交 ID") }
        let text = (prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        func replay() throws -> DigitalHumanRun? {
            if let requestID, lab.deletedRequestIds?.contains(requestID) == true { throw DigitalHumanError.message("该提交已删除，不会重新生成") }
            if let requestID, let prior = lab.runs.first(where: { $0.requestId == requestID }) {
                guard prior.method == id, prior.video == video, prior.voice == voice, (prior.prompt ?? "") == text else {
                    throw DigitalHumanError.message("提交 ID 已绑定不同的运行")
                }
                return prior
            }
            return nil
        }
        if let prior = try replay() { return prior }
        guard let method = self.method(id) else { throw DigitalHumanError.message("没有这个方案") }
        guard method.runnable else { throw DigitalHumanError.message("\(method.name) 是外部服务：在那边做好后用「导入结果」放进来") }
        let videoSource = source(video), voiceSource = source(voice)
        if method.needs.contains("video"), videoSource?.kind != "video" && videoSource?.kind != "image" { throw DigitalHumanError.message("先选一段视频素材") }
        if method.needs.contains("voice"), voiceSource?.kind != "voice" { throw DigitalHumanError.message("先选一段声音素材") }
        if method.needs.contains("prompt"), text.isEmpty { throw DigitalHumanError.message("这个方案要一句画面描述") }
        guard text.utf8.count <= 8_000 else { throw DigitalHumanError.message("画面描述过长") }
        guard let v = videoSource, let a = voiceSource else { throw DigitalHumanError.message("请选择有效的视频和声音") }
        let (vu, _) = try Self.checkedMedia(v.path, kind: v.kind)
        let (au, _) = try Self.checkedMedia(a.path, kind: "voice")
        let vd: Double
        if v.kind == "image" {
            guard !method.worknodeComposite, NSImage(contentsOf: vu)?.isValid == true else { throw DigitalHumanError.message("此方案需要有效视频或图片") }
            vd = 5
        } else {
            vd = try await Self.inspect(vu, video: true, audio: false)
        }
        let ad = try await Self.inspect(au, video: false, audio: true)
        guard vd.isFinite, vd >= 0.1, ad >= 0.1, ad <= 120 else { throw DigitalHumanError.message("参考视频需有效；声音需为 0.1–120 秒") }
        if let max = method.maxVoiceS, ad > max { throw DigitalHumanError.message("\(method.name) 一次最多 \(Int(max)) 秒声音") }
        // Actor awaits above can interleave with another browser or agent submission.
        try requireWritable()
        if let prior = try replay() { return prior }
        guard source(video)?.path == v.path, source(voice)?.path == a.path else { throw DigitalHumanError.message("素材已经改变，请重新选择") }
        if let active = lab.runs.first(where: { $0.method == id && $0.video == video && $0.voice == voice && busy($0) }) {
            throw DigitalHumanError.message("相同素材已有运行 \(active.id)，请查看结果，勿重复提交。")
        }
        if method.provider == "kaggle", lab.runs.contains(where: { $0.method == id && (busy($0) || providerReceipt($0) != nil) }) {
            throw DigitalHumanError.message("Kaggle 有运行尚未确认结束，可恢复原任务；不要重传素材。")
        }
        if lab.runs.contains(where: {
            $0.method == id && $0.video == video && $0.voice == voice && $0.status == "interrupted"
                && (!method.free || hasWorknodeReceipt($0))
        }) { throw DigitalHumanError.message("先核对中断的旧任务；不能确认费用和状态时勿重复生成。") }
        let estimate = method.estimate(voiceS: ad, videoS: vd)
        let budget: Double
        if method.free { budget = 0 }
        else {
            guard estimate.isFinite, estimate > 0, let approved = confirmUSD, approved.isFinite, approved > 0 else {
                throw DigitalHumanError.message("没有有效费用估算及明确的预算确认")
            }
            let bound = method.provider == "hf" ? max(0.30, estimate) : estimate
            guard approved + 0.0000001 >= bound else { throw DigitalHumanError.message(String(format: "预算不足；这次至少需要确认 $%.3f", bound)) }
            // The HF CLI accepts dollar ceilings to cent precision; never round upward.
            budget = method.provider == "hf" ? floor(approved * 100 + 0.0000001) / 100 : approved
            guard budget + 0.0000001 >= bound else { throw DigitalHumanError.message("请以整美分确认足够的预算") }
        }
        if method.worknodeComposite {
            guard remoteTasks.isEmpty else { throw DigitalHumanError.message("GNM Worknode 已有运行进行中") }
            guard let v = videoSource, v.kind == "video", let a = voiceSource, a.kind == "voice" else {
                throw DigitalHumanError.message("GNM 需要原视频和目标声音")
            }
            guard vd <= 60, ad <= 120 else {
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
            run.requestId = requestID; run.expectedVoiceS = ad; run.prompt = text.isEmpty ? nil : text
            try admit(run)
            remoteTasks[runID] = Task { @MainActor [weak self] in
                var code: Int32 = 0
                do {
                    let report = try await DigitalHumanRemoteRunner().run(id: runID, video: vu, voice: au, output: out, engine: engine, supervisor: supervisor, maya: method.id == "gnm-maya-worknode", ownerEngine: method.ownerEngine)
                    try Data(report.utf8).write(to: log, options: .atomic)
                } catch {
                    code = error is DigitalHumanRemoteTerminal ? 1 : 75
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
            "{budget_usd}": String(format: "%.2f", budget),
        ]
        let arguments = argv.map { arg in values.reduce(arg) { $0.replacingOccurrences(of: $1.key, with: $1.value) } }
        let log = dir.appendingPathComponent("run.log")
        FileManager.default.createFile(atPath: log.path, contents: Data((arguments.joined(separator: " ") + "\n").utf8),
                                       attributes: [.posixPermissions: 0o600])
        var run = DigitalHumanRun(id: runID, method: method.id, methodName: method.name, video: videoSource?.id, voice: voiceSource?.id,
                                  prompt: text.isEmpty ? nil : text, status: "running", createdAt: Date(), startedAt: Date())
        run.costUsd = method.free ? 0 : nil
        run.estimatedUsd = method.free ? nil : estimate
        run.budgetUsd = method.free ? nil : budget
        run.requestId = requestID
        run.expectedVoiceS = ad
        run.costNote = method.free ? "免费额度" : "实际费用待核实"
        run.output = out.path
        let token = UUID().uuidString.lowercased()
        run.localAttempt = token
        try admit(run)
        do {
            try launchProcess(runID: runID, directory: dir, log: log, arguments: arguments, token: token)
        } catch {
            update(runID) { $0.status = "failed"; $0.error = "无法启动本机运行器；未提交。"; $0.finishedAt = Date() }
        }
        return self.run(runID) ?? run
    }

    private func launchProcess(runID: String, directory dir: URL, log: URL, arguments: [String], token: String) throws {
        guard let supervisor = Bundle.main.url(forResource: "neo-dh-supervise", withExtension: "py") else {
            throw DigitalHumanError.message("缺失运行监督器")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let timeout = method(run(runID)?.method ?? "")?.provider == "kaggle" ? "52200" : "3600"
        process.arguments = ["python3", supervisor.path, token, timeout] + arguments
        process.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "\(home)/.cargo/bin", "\(home)/.neo/bin", "/opt/homebrew/bin", "/usr/local/bin",
                       "/usr/bin", "/bin", env["PATH"] ?? ""].joined(separator: ":")
        env["NEO_DH_RUN_DIR"] = dir.path
        process.environment = env
        if !FileManager.default.fileExists(atPath: log.path) {
            guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw DigitalHumanError.message("无法创建运行日志")
            }
        }
        let handle = try FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { [weak self] p in
            try? handle.close()
            Task { @MainActor in
                guard let self, self.run(runID)?.localAttempt == token else { return }
                self.processes[runID] = nil
                await self.readAttempt(runID, processExited: true)
            }
        }
        do { try process.run() } catch { try? handle.close(); throw error }
        processes[runID] = process
    }

    private struct AttemptReceipt: Decodable { let token: String; let state: String; let code: Int32?; let updated: Double? }
    private func attemptFile(_ id: String, _ token: String, _ suffix: String) -> URL? {
        guard UUID(uuidString: token) != nil else { return nil }
        return runDirectory(id).appendingPathComponent("attempt-\(token).\(suffix)")
    }
    private func receipt(_ r: DigitalHumanRun) -> AttemptReceipt? {
        guard let token = r.localAttempt, let path = attemptFile(r.id, token, "json"),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
              let size = attrs[.size] as? NSNumber, size.intValue <= 4096,
              let bytes = try? Data(contentsOf: path),
              let value = try? JSONDecoder().decode(AttemptReceipt.self, from: bytes), value.token == token else { return nil }
        return value
    }
    private func readAttempt(_ id: String, processExited: Bool = false) async {
        guard let r = run(id), ["running", "stopping"].contains(r.status) else { return }
        switch receipt(r)?.state {
        case "done":
            await finish(id, code: 0, killed: false)
        case "stopped":
            await finish(id, code: 130, killed: true)
        case "failed", "timeout":
            await finish(id, code: 1, killed: false)
        default:
            if processExited {
                update(id) { $0.status = "interrupted"; $0.error = "运行监督器中断；未确认远端任务结束，请勿重复提交。"; $0.finishedAt = Date() }
            }
        }
    }
    private func monitor(_ id: String) {
        guard recoveryTasks[id] == nil else { return }
        recoveryTasks[id] = Task { @MainActor [weak self] in
            // A crash before spawn and a lost submission look the same without
            // a receipt; never guess. An exact terminal receipt can be replayed.
            let began = Date()
            while let self, let r = self.run(id), ["running", "stopping"].contains(r.status), !Task.isCancelled {
                await self.readAttempt(id)
                if !["running", "stopping"].contains(self.run(id)?.status ?? "") { break }
                let maxWait: TimeInterval = self.method(r.method)?.provider == "kaggle" ? 52_500 : 3_900
                let age = Date().timeIntervalSince(r.startedAt ?? r.createdAt)
                let receipt = self.receipt(r)
                let stale = receipt?.updated.map { TimeInterval(Date().timeIntervalSince1970 - $0) > (receipt?.state == "verifying" ? 240 : 135) } ?? false
                if stale || age > maxWait || (receipt == nil && Date().timeIntervalSince(began) > 15) {
                    self.update(id) { $0.status = "interrupted"; $0.error = "没有完整的结束回执，远端任务状态未知；未重新生成。" }
                    break
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self?.recoveryTasks[id] = nil
        }
    }

    private func hasWorknodeReceipt(_ r: DigitalHumanRun) -> Bool {
        guard method(r.method)?.worknodeComposite == true else { return false }
        let file = runDirectory(r.id).appendingPathComponent("worknode-attempt")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
              let size = attrs[.size] as? NSNumber, (1...64).contains(size.intValue),
              let value = try? String(contentsOf: file, encoding: .utf8), value == r.id else { return false }
        return true
    }

    private func providerReceipt(_ r: DigitalHumanRun) -> String? {
        let provider = r.method == "happywan-r2v" ? "happywan" : r.method == "infinitetalk-kaggle" ? "kaggle" : nil
        guard let provider, !busy(r), ["failed", "interrupted", "cancelled"].contains(r.status) else { return nil }
        let file = runDirectory(r.id).appendingPathComponent(provider + "-receipt.json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
              let size = attrs[.size] as? NSNumber, (1...4096).contains(size.intValue),
              let bytes = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let state = obj["state"] as? String else { return nil }
        if provider == "happywan",
           let task = obj["task_id"] as? String, UUID(uuidString: task) != nil,
           ["submitted", "PENDING", "RUNNING", "SUCCEEDED"].contains(state) { return provider }
        if provider == "kaggle", obj["version"] as? Int == 1,
           let kernel = obj["kernel"] as? String,
           kernel.range(of: "^[a-z0-9][a-z0-9_-]{0,63}/neo-dh-[a-f0-9]{18}$", options: .regularExpression) != nil,
           ["submitted", "queued", "running", "complete", "cancel_requested", "new_script"].contains(state) { return provider }
        return nil
    }

    func canResume(_ r: DigitalHumanRun) -> Bool {
        canResumeVideoRetalk(r) || providerReceipt(r) != nil || (["failed", "interrupted", "cancelled"].contains(r.status) && !busy(r) && hasWorknodeReceipt(r))
    }

    func resume(_ id: String) throws {
        guard let r = run(id), canResume(r) else { throw DigitalHumanError.message("没有可恢复的原任务；不会重新生成") }
        if canResumeVideoRetalk(r) { try resumeVideoRetalk(id); return }
        if let provider = providerReceipt(r) {
            guard let script = Bundle.main.url(forResource: "neo-dh-providers", withExtension: "py") else { throw DigitalHumanError.message("缺失方案恢复脚本") }
            let dir = runDirectory(id)
            try resumeLocal(id, command: ["python3", script.path, provider, dir.path, dir.appendingPathComponent("result.mp4").path, "--resume-only"])
            return
        }
        try requireWritable()
        guard remoteTasks.isEmpty else { throw DigitalHumanError.message("已有 Worknode 任务在查询或运行") }
        guard let index = lab.runs.firstIndex(where: { $0.id == id }) else { return }
        var next = r; next.status = "running"; next.error = nil; next.finishedAt = nil
        lab.runs[index] = next
        do { try persist() } catch { lab.runs[index] = r; throw error }
        startWorknodeRecovery(id)
    }

    private func startWorknodeRecovery(_ id: String) {
        let dir = runDirectory(id), output = dir.appendingPathComponent("result.mp4")
        remoteTasks[id] = Task { @MainActor [weak self] in
            var code: Int32 = 0
            do {
                let report = try await DigitalHumanRemoteRunner().resume(id: id, output: output)
                try Data(report.utf8).write(to: dir.appendingPathComponent("run.log"), options: .atomic)
            } catch {
                code = error is DigitalHumanRemoteTerminal ? 1 : 75
                try? Data(error.localizedDescription.utf8).write(to: dir.appendingPathComponent("run.log"), options: .atomic)
            }
            self?.remoteTasks[id] = nil
            await self?.finish(id, code: code, killed: Task.isCancelled)
        }
    }

    /// A browser may resume only the recorded task in an existing failed
    /// VideoRetalk run; no input media is prepared/uploaded on this path.
    func canResumeVideoRetalk(_ r: DigitalHumanRun) -> Bool {
        guard r.method == "videoretalk-bailian", ["failed", "cancelled", "interrupted"].contains(r.status), !busy(r),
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
        let dir = runDirectory(id)
        try resumeLocal(id, command: ["python3", script.path, dir.path, dir.appendingPathComponent("result.mp4").path, "--resume-only"])
    }

    private func resumeLocal(_ id: String, command: [String]) throws {
        guard let index = lab.runs.firstIndex(where: { $0.id == id }), !busy(lab.runs[index]) else {
            throw DigitalHumanError.message("正在运行，不可重复恢复")
        }
        let dir = runDirectory(id), out = dir.appendingPathComponent("result.mp4")
        let log = dir.appendingPathComponent("run.log")
        try requireWritable()
        let previous = lab.runs[index]
        let token = UUID().uuidString.lowercased()
        var run = previous
        run.status = "running"; run.error = nil; run.finishedAt = nil
        run.output = out.path; run.startedAt = Date(); run.localAttempt = token
        lab.runs[index] = run
        do { try persist() } catch { lab.runs[index] = previous; throw error }
        do {
            try launchProcess(runID: id, directory: dir, log: log, arguments: command, token: token)
        } catch {
            lab.runs[index] = previous; save(); throw error
        }
    }

    private func retalkNotSubmittedOrTerminal(_ id: String) -> Bool {
        let path = runDirectory(id).appendingPathComponent("videoretalk-receipt.json")
        if !FileManager.default.fileExists(atPath: path.path) {
            // A dangling symlink or inaccessible file is not proof of absence.
            do { _ = try FileManager.default.attributesOfItem(atPath: path.path); return false }
            catch let e as NSError { return e.domain == NSCocoaErrorDomain && e.code == NSFileNoSuchFileError }
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let bytes = try? Data(contentsOf: path), bytes.count <= 4096,
              let obj = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let state = obj["state"] as? String else { return false }
        return ["FAILED", "CANCELED"].contains(state)
    }

    private func finish(_ id: String, code: Int32, killed: Bool) async {
        guard let initial = run(id), ["running", "stopping"].contains(initial.status) else { return }
        let end = Date()
        let dir = runDirectory(id)
        let actualDuration: Double?
        if code == 0, let output = initial.output {
            actualDuration = try? await Self.inspect(URL(fileURLWithPath: output), video: true, audio: true)
        } else { actualDuration = nil }
        // Re-find by ID after AVFoundation awaits; another command may insert rows.
        guard let index = lab.runs.firstIndex(where: { $0.id == id }),
              let current = run(id), current.localAttempt == initial.localAttempt else { return }
        var r = lab.runs[index]
        r.finishedAt = end
        if let start = r.startedAt { r.wallS = (end.timeIntervalSince(start) * 10).rounded() / 10 }
        // The historical HF adapter's gpu_seconds.txt was elapsed wall time,
        // not provider usage. New runs leave GPU seconds unknown until measured.
        let m = method(r.method)
        if r.status == "stopping" || killed {
            r.status = "cancelled"; r.error = "本机等待已停止。若提供方已接收任务，仍可能执行和计费；请核对远端记录。"
        } else if let d = actualDuration,
                  r.expectedVoiceS.map({ abs(d - $0) <= (r.method == "happywan-r2v" ? 1.9 : 0.35) }) ?? true {
            r.status = "done"; r.outputDurationS = d
        } else {
            // A new supervised Retalk run writes its receipt BEFORE creating
            // any paid task. Missing receipt therefore proves it failed only
            // during local preparation/free temporary uploads. A provider's
            // terminal failure also proves the original task is no longer live.
            let safeRetalkFailure = r.localAttempt != nil && r.method == "videoretalk-bailian"
                && retalkNotSubmittedOrTerminal(r.id)
            r.status = code != 0 && ((m?.free == false && !safeRetalkFailure) || (code == 75 && hasWorknodeReceipt(r))) ? "interrupted" : "failed"
            r.error = code == 0 ? "成品缺失、损坏或音视频时长不完整，未标记完成。" : Self.tail(dir.appendingPathComponent("run.log"))
            if r.status == "interrupted" { r.error = (r.error ?? "") + "\n远端状态及实际费用未确认，不会自动重新提交。" }
        }
        if m?.free == false {
            r.costUsd = nil; r.costNote = "实际费用待核实"
        }
        lab.runs[index] = r
        save()
    }

    static func logTail(_ url: URL, bytes: Int) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
            return String(decoding: try handle.read(upToCount: bytes) ?? Data(), as: UTF8.self)
        } catch { return nil }
    }

    static func tail(_ url: URL, lines: Int = 6) -> String {
        guard let text = logTail(url, bytes: 16_384) else { return "运行失败" }
        let last = text.split(whereSeparator: \.isNewline).suffix(lines).joined(separator: "\n")
        return String(last.suffix(800))
    }

    func cancel(_ id: String) throws {
        guard let index = lab.runs.firstIndex(where: { $0.id == id }), lab.runs[index].status == "running" else {
            throw DigitalHumanError.message("这次运行不在进行中")
        }
        try requireWritable()
        let run = lab.runs[index]
        if let token = run.localAttempt, let stop = attemptFile(id, token, "stop") {
            try Data().write(to: stop, options: .atomic)
        }
        lab.runs[index].status = "stopping"
        save()
        remoteTasks[id]?.cancel()
        // The local supervisor watches the exact marker and terminates the
        // process group with a cleanup grace period. Do not erase the receipt.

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
        run.outputDurationS = try await Self.inspect(url, video: true, audio: false)
        guard costUSD.map({ $0.isFinite && $0 >= 0 }) ?? true, wallS.map({ $0.isFinite && $0 >= 0 }) ?? true else {
            throw DigitalHumanError.message("时长和费用必须是有效的非负数值")
        }
        try requireWritable()
        run.wallS = wallS
        run.costUsd = costUSD
        run.costNote = costUSD == nil ? nil : "导入时填写"
        run.notes = notes
        lab.runs.insert(run, at: 0)
        save()
        return run
    }

    func rate(_ id: String, ratings: [String: Int?], notes: String?) throws {
        try requireWritable()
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
        try requireWritable()
        guard let run = run(id) else { throw DigitalHumanError.message("没有这次运行") }
        guard !busy(run) else { throw DigitalHumanError.message("先停下这次运行") }
        let before = lab
        if let key = run.requestId { lab.deletedRequestIds = (lab.deletedRequestIds ?? []) + [key] }
        lab.runs.removeAll { $0.id == id }
        do { try persist() } catch { lab = before; throw error }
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

    /// Bounded readback of the private canonical-input receipt. Neither source
    /// paths nor hashes need to be exposed to the browser; show actual sizes.
    func normalizedInput(_ id: String) -> [String: Any]? {
        guard run(id) != nil, id.range(of: "^r-[0-9]{4}-[0-9]{6}-[0-9a-f]{4}$", options: .regularExpression) != nil else { return nil }
        let file = runDirectory(id).appendingPathComponent("normalized/receipt.json")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let permissions = attrs[.posixPermissions] as? NSNumber, permissions.intValue & 0o077 == 0,
              let size = attrs[.size] as? NSNumber, (1...8192).contains(size.intValue),
              let data = try? Data(contentsOf: file),
              let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              r["profile"] as? String == "playground-h264-720p25-mp3-mono16k48-v1",
              let video = r["video"] as? [String: Any], let voice = r["voice"] as? [String: Any],
              let originals = r["originals"] as? [String: [String: Any]],
              let width = video["width"] as? Int, let height = video["height"] as? Int,
              let frames = video["frames"] as? Int, let vb = video["bytes"] as? Int, let ab = voice["bytes"] as? Int,
              let ov = originals["video"]?["bytes"] as? Int, let oa = originals["voice"]?["bytes"] as? Int,
              width > 0, height > 0, frames > 0, vb > 0, ab > 0, ov > 0, oa > 0
        else { return nil }
        return ["width": width, "height": height, "frames": frames, "fps": 25, "video_bytes": vb,
                "voice_bytes": ab, "original_video_bytes": ov, "original_voice_bytes": oa,
                "video_codec": "H.264", "voice_codec": "MP3"]
    }

    func logText(_ id: String) -> String? {
        guard run(id) != nil else { return nil }
        guard let text = Self.logTail(runDirectory(id).appendingPathComponent("run.log"), bytes: 16_384) else { return nil }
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
