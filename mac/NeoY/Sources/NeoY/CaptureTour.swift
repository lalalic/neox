import AppKit
import Combine
import Foundation
import RecordingPlanKit

/// One recorded take of one shot. File paths are relative to the plan folder.
struct PlanTake: Codable, Sendable, Equatable, Identifiable {
    var id: String { "\(shotID)#\(number)" }
    let shotID: String
    let number: Int
    let createdAt: Date
    var durationS: Double
    var files: [String]
    var evaluation: TakeEvaluation?
    var transcript: String?

    enum CodingKeys: String, CodingKey {
        case shotID = "shot_id", number, createdAt = "created_at", durationS = "duration_s", files, evaluation, transcript
    }
}

/// The owner's decision on a shot: kept (with the take used), skipped, or
/// existing (an automatic capture already covers it, so no human take).
struct PlanShotDecision: Codable, Sendable, Equatable {
    var status: String
    var take: Int?
    var capture: String?
}

/// Progress for one plan, saved next to plan.json as progress.json.
struct CaptureTourSession: Codable, Sendable, Equatable {
    var sessionID: String
    var tourID: String
    var state: String
    var currentShotID: String?
    var takes: [PlanTake]
    var decisions: [String: PlanShotDecision]
    var startedAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id", tourID = "tour_id", state, currentShotID = "current_shot_id", takes, decisions
        case startedAt = "started_at", updatedAt = "updated_at"
    }
}

/// Recording plans (录制计划): each plan folder holds `plan.json`,
/// `progress.json` and `takes/<shot_id>/take-<n>.mov` with `take-<n>.json`.
/// A plan folder is `<Neo data>/recording-plans/<tour_id>/` unless the plan
/// was opened from a plan.json somewhere else, such as a product's material
/// library next to its automatic captures; `links.json` remembers where.
///
/// A plan file `<name>.rp.json` (the recording plan 小程序's own kind of
/// file in a Neo project) stays where it is and owns `<name>.progress.json`
/// and `<name>.takes/` beside it, so several plans can share one folder.
@MainActor
final class CaptureTourStore: ObservableObject {
    static let shared = CaptureTourStore()
    @Published private(set) var plan: CaptureTourManifest?
    @Published private(set) var session: CaptureTourSession?

    let root: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private static let activeKey = "NeoRecordingPlanActiveTour"
    private let defaults: UserDefaults
    /// tour_id -> plan folder outside `root`.
    private var links: [String: String] = [:]
    private var linksURL: URL { root.appendingPathComponent("links.json") }

    init(root: URL = NeoYPaths.supportDirectory.appendingPathComponent("recording-plans", isDirectory: true),
         defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        links = (try? Data(contentsOf: linksURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        if let active = defaults.string(forKey: Self.activeKey) { try? open(tourID: active, notify: false) }
    }

    // MARK: locations

    nonisolated static let planFileSuffix = ".rp.json"
    /// The `.rp.json` file a plan was opened from, if it was.
    private func planFile(_ tourID: String) -> URL? {
        guard let path = links[tourID], path.lowercased().hasSuffix(Self.planFileSuffix) else { return nil }
        return URL(fileURLWithPath: path)
    }
    /// `<name>` of `<name>.rp.json`.
    private func planStem(_ file: URL) -> String { String(file.lastPathComponent.dropLast(Self.planFileSuffix.count)) }
    /// Where the takes of a plan go, relative to its folder.
    func takesFolder(_ tourID: String) -> String { planFile(tourID).map { planStem($0) + ".takes" } ?? "takes" }

    func directory(_ tourID: String) -> URL {
        if let file = planFile(tourID) { return file.deletingLastPathComponent() }
        if let path = links[tourID] { return URL(fileURLWithPath: path, isDirectory: true) }
        return root.appendingPathComponent(tourID, isDirectory: true)
    }

    private func setLink(_ tourID: String, folder: URL?) {
        let standard = folder?.standardizedFileURL.path
        let defaultPath = root.appendingPathComponent(tourID, isDirectory: true).standardizedFileURL.path
        links[tourID] = (standard == nil || standard == defaultPath) ? nil : standard
        if let data = try? encoder.encode(links) { try? data.write(to: linksURL, options: .atomic) }
    }

    /// A path from a shot's `existing` footage: absolute, or relative to the
    /// plan folder (it may point to sibling folders with `..`).
    func existingURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty, let plan else { return nil }
        if path.hasPrefix("/") || path.hasPrefix("~") { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return directory(plan.tourID).appendingPathComponent(path).standardizedFileURL
    }
    func planURL(_ tourID: String) -> URL { planFile(tourID) ?? directory(tourID).appendingPathComponent("plan.json") }
    private func progressURL(_ tourID: String) -> URL {
        if let file = planFile(tourID) { return directory(tourID).appendingPathComponent(planStem(file) + ".progress.json") }
        return directory(tourID).appendingPathComponent("progress.json")
    }
    func url(forRelative path: String) -> URL? {
        guard let plan, !path.contains(".."), !path.hasPrefix("/") else { return nil }
        return directory(plan.tourID).appendingPathComponent(path)
    }

    /// Where the next take of `shot` goes. The folder is created on demand.
    func nextTakeFiles(for shot: CaptureShot) throws -> (number: Int, main: URL, camera: URL?, relative: [String]) {
        guard let plan else { throw RecordingPlanError.invalid("No recording plan is open") }
        let number = (session?.takes.filter { $0.shotID == shot.id }.map(\.number).max() ?? 0) + 1
        let takes = takesFolder(plan.tourID)
        let folder = directory(plan.tourID).appendingPathComponent("\(takes)/\(shot.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let main = "\(takes)/\(shot.id)/take-\(number).mov"
        let camera = shot.captureKind == "screen_camera" ? "\(takes)/\(shot.id)/take-\(number)-camera.mov" : nil
        let dir = directory(plan.tourID)
        return (number, dir.appendingPathComponent(main), camera.map { dir.appendingPathComponent($0) }, [main] + (camera.map { [$0] } ?? []))
    }

    // MARK: lifecycle

    /// Save and open a plan. Takes and decisions recorded for the same
    /// tour_id are kept, so starting an edited plan again resumes it.
    /// `folder` keeps the plan where its plan.json already is (for example in
    /// a product's material library) instead of the default Neo folder.
    @discardableResult
    func start(_ manifest: CaptureTourManifest, folder: URL? = nil) throws -> CaptureTourSession {
        let valid = try manifest.validated()
        if let folder { setLink(valid.tourID, folder: folder) }
        try FileManager.default.createDirectory(at: directory(valid.tourID), withIntermediateDirectories: true)
        try write(valid, to: planURL(valid.tourID))
        try open(tourID: valid.tourID, notify: false)
        guard var value = session else { throw RecordingPlanError.invalid("Could not open the plan") }
        value.state = nextUndecided(after: nil, in: valid, value) == nil ? "completed" : "ready"
        if value.currentShotID == nil || !valid.shots.contains(where: { $0.id == value.currentShotID }) {
            value.currentShotID = nextUndecided(after: nil, in: valid, value) ?? valid.shots.first?.id
        }
        commit(value)
        NotificationCenter.default.post(name: .captureTourStarted, object: nil, userInfo: ["session_id": value.sessionID])
        return value
    }

    /// Open a `<name>.rp.json` plan file where it is. The file is not rewritten
    /// until the plan is edited; takes and progress go beside it.
    @discardableResult
    func openFile(_ url: URL) throws -> CaptureTourSession {
        let file = url.standardizedFileURL
        guard file.lastPathComponent.lowercased().hasSuffix(Self.planFileSuffix), file.lastPathComponent.count > Self.planFileSuffix.count
        else { throw RecordingPlanError.invalid("a plan file must end in .rp.json") }
        let manifest = try decoder.decode(CaptureTourManifest.self, from: Data(contentsOf: file)).validated()
        if let type = manifest.type, type != "record-plan" { throw RecordingPlanError.invalid("this file's type is \(type), not record-plan") }
        setLink(manifest.tourID, folder: file)
        try open(tourID: manifest.tourID, notify: false)
        guard var value = session, let plan else { throw RecordingPlanError.invalid("Could not open the plan") }
        if value.currentShotID == nil || !plan.shots.contains(where: { $0.id == value.currentShotID }) {
            value.currentShotID = nextUndecided(after: nil, in: plan, value) ?? plan.shots.first?.id
        }
        value.state = nextUndecided(after: nil, in: plan, value) == nil ? "completed" : (value.state == "completed" ? "ready" : value.state)
        commit(value)
        NotificationCenter.default.post(name: .captureTourStarted, object: nil, userInfo: ["session_id": value.sessionID])
        return value
    }

    func open(tourID: String, notify: Bool = true) throws {
        guard CaptureTourManifest.isSafeID(tourID) else { throw RecordingPlanError.invalid("Invalid tour_id") }
        let data = try Data(contentsOf: planURL(tourID))
        let manifest = try decoder.decode(CaptureTourManifest.self, from: data).validated()
        var progress = (try? Data(contentsOf: progressURL(tourID))).flatMap { try? decoder.decode(CaptureTourSession.self, from: $0) }
            ?? CaptureTourSession(sessionID: UUID().uuidString, tourID: tourID, state: "ready", currentShotID: manifest.shots.first?.id,
                                  takes: [], decisions: [:], startedAt: Date(), updatedAt: Date())
        progress.tourID = tourID
        plan = manifest
        session = progress
        defaults.set(tourID, forKey: Self.activeKey)
        if notify { NotificationCenter.default.post(name: .captureTourStarted, object: nil, userInfo: ["session_id": progress.sessionID]) }
    }

    /// Close the open plan. Nothing on disk is deleted.
    func cancel() {
        plan = nil
        session = nil
        defaults.removeObject(forKey: Self.activeKey)
        NotificationCenter.default.post(name: .captureTourCancelled, object: nil)
    }

    struct PlanSummary: Identifiable, Equatable {
        var id: String
        var title: String
        var shots: Int
        var kept: Int
        var updatedAt: Date?
    }

    func listPlans() -> [PlanSummary] {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let ids = Array(Set(items.map(\.lastPathComponent) + links.keys))
        return ids.compactMap { id -> PlanSummary? in
            guard CaptureTourManifest.isSafeID(id), let data = try? Data(contentsOf: planURL(id)),
                  let manifest = try? decoder.decode(CaptureTourManifest.self, from: data) else { return nil }
            let progress = (try? Data(contentsOf: progressURL(id))).flatMap { try? decoder.decode(CaptureTourSession.self, from: $0) }
            return PlanSummary(id: id, title: manifest.title, shots: manifest.shots.count,
                               kept: progress?.decisions.values.filter { $0.status == "kept" }.count ?? 0,
                               updatedAt: progress?.updatedAt)
        }.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    // MARK: editing

    func replacePlan(_ manifest: CaptureTourManifest) throws {
        guard let current = plan, manifest.tourID == current.tourID else { throw RecordingPlanError.invalid("tour_id must match the open plan") }
        let valid = try manifest.validated()
        try write(valid, to: planURL(valid.tourID))
        plan = valid
        guard var value = session else { return }
        let ids = Set(valid.shots.map(\.id))
        value.decisions = value.decisions.filter { ids.contains($0.key) }
        if let current = value.currentShotID, !ids.contains(current) { value.currentShotID = nextUndecided(after: nil, in: valid, value) }
        value.state = nextUndecided(after: nil, in: valid, value) == nil ? "completed" : (value.state == "completed" ? "ready" : value.state)
        commit(value)
    }

    func updateShot(_ shot: CaptureShot) {
        guard var manifest = plan, let index = manifest.shots.firstIndex(where: { $0.id == shot.id }) else { return }
        manifest.shots[index] = shot
        try? replacePlan(manifest)
    }

    func updateTitle(_ title: String) {
        guard var manifest = plan, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        manifest.title = title
        try? replacePlan(manifest)
    }

    @discardableResult
    func addShot(after id: String?) -> String? {
        guard var manifest = plan else { return nil }
        var n = manifest.shots.count + 1
        while manifest.shots.contains(where: { $0.id == "shot-\(n)" }) { n += 1 }
        let shot = CaptureShot(id: "shot-\(n)", title: "新的一条", kind: "screen", targetDurationS: 30)
        let index = id.flatMap { target in manifest.shots.firstIndex { $0.id == target } }.map { $0 + 1 } ?? manifest.shots.count
        manifest.shots.insert(shot, at: index)
        try? replacePlan(manifest)
        return shot.id
    }

    func deleteShot(_ id: String) {
        guard var manifest = plan, manifest.shots.count > 1 else { return }
        manifest.shots.removeAll { $0.id == id }
        try? replacePlan(manifest)
    }

    func moveShots(from source: IndexSet, to destination: Int) {
        guard var manifest = plan else { return }
        manifest.shots.move(fromOffsets: source, toOffset: destination)
        try? replacePlan(manifest)
    }

    // MARK: takes and decisions

    func select(_ shotID: String) {
        guard var value = session, plan?.shots.contains(where: { $0.id == shotID }) == true else { return }
        value.currentShotID = shotID
        commit(value)
    }

    func setRecording(_ recording: Bool) {
        guard var value = session else { return }
        value.state = recording ? "recording" : (value.state == "completed" ? "completed" : "ready")
        commit(value)
    }

    @discardableResult
    func addTake(shot: CaptureShot, number: Int, files: [String], measurement: TakeMeasurement, evaluation: TakeEvaluation) -> PlanTake? {
        guard let plan, var value = session else { return nil }
        let take = PlanTake(shotID: shot.id, number: number, createdAt: Date(), durationS: measurement.durationS,
                            files: files, evaluation: evaluation, transcript: measurement.transcript)
        value.takes.append(take)
        value.currentShotID = shot.id
        value.state = "ready"
        commit(value)
        // A self-contained record beside the media for agents and editors.
        writeRecord(plan: plan, shot: shot, take: take, measurement: measurement, evaluation: evaluation)
        return take
    }

    /// Transcribe a saved take again from its file and re-judge it, for
    /// example after the live recogniser missed the speech.
    @discardableResult
    func reevaluate(shotID: String, take number: Int) async -> PlanTake? {
        guard let plan, let shot = plan.shots.first(where: { $0.id == shotID }),
              let index = session?.takes.firstIndex(where: { $0.shotID == shotID && $0.number == number }),
              let take = session?.takes[index], let main = take.files.first, let url = url(forRelative: main) else { return nil }
        let recordURL = directory(plan.tourID).appendingPathComponent("\(takesFolder(plan.tourID))/\(shotID)/take-\(number).json")
        let stored = (try? Data(contentsOf: recordURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["measurement"]
            .flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? decoder.decode(TakeMeasurement.self, from: $0) }
        var measurement = stored ?? TakeMeasurement(durationS: take.durationS, transcript: take.transcript ?? "", segments: [],
                                                    loudnessDB: [], speechAvailable: false)
        if let full = await PlanFileTranscriber.transcribe(url, language: plan.speechLanguage), !full.text.isEmpty {
            measurement.transcript = full.text
            measurement.segments = full.segments
            measurement.speechAvailable = true
        }
        let evaluation = TakeEvaluator.evaluate(measurement, shot: shot, language: plan.speechLanguage)
        guard var value = session, value.takes.indices.contains(index) else { return nil }
        value.takes[index].evaluation = evaluation
        value.takes[index].transcript = measurement.transcript
        commit(value)
        writeRecord(plan: plan, shot: shot, take: value.takes[index], measurement: measurement, evaluation: evaluation)
        return value.takes[index]
    }

    private func writeRecord(plan: CaptureTourManifest, shot: CaptureShot, take: PlanTake,
                             measurement: TakeMeasurement, evaluation: TakeEvaluation) {
        let record: [String: Any] = [
            "tour_id": plan.tourID, "shot_id": shot.id, "take": take.number,
            "created_at": ISO8601DateFormatter().string(from: take.createdAt),
            "files": take.files,
            "shot": (try? JSONSerialization.jsonObject(with: encoder.encode(shot))) ?? [:],
            "measurement": (try? JSONSerialization.jsonObject(with: encoder.encode(measurement))) ?? [:],
            "evaluation": (try? JSONSerialization.jsonObject(with: encoder.encode(evaluation))) ?? [:],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory(plan.tourID).appendingPathComponent("\(takesFolder(plan.tourID))/\(shot.id)/take-\(take.number).json"), options: .atomic)
        }
    }

    func keep(shotID: String, take number: Int, advance: Bool = true) {
        decide(shotID, PlanShotDecision(status: "kept", take: number), advance: advance)
    }

    func skip(shotID: String) { decide(shotID, PlanShotDecision(status: "skipped", take: nil), advance: true) }

    /// The owner watched the existing footage and it is good enough: no
    /// human take is needed for this shot.
    func useExisting(shotID: String, capture: String?, advance: Bool = false) {
        decide(shotID, PlanShotDecision(status: "existing", take: nil, capture: capture), advance: advance)
    }

    func reopen(shotID: String) {
        guard var value = session else { return }
        value.decisions[shotID] = nil
        value.currentShotID = shotID
        if value.state == "completed" { value.state = "ready" }
        commit(value)
    }

    private func decide(_ shotID: String, _ decision: PlanShotDecision, advance: Bool) {
        guard let plan, var value = session else { return }
        value.decisions[shotID] = decision
        if advance { value.currentShotID = nextUndecided(after: shotID, in: plan, value) ?? value.currentShotID }
        let done = nextUndecided(after: nil, in: plan, value) == nil
        value.state = done ? "completed" : "ready"
        commit(value)
        if done { NotificationCenter.default.post(name: .captureTourCompleted, object: nil, userInfo: ["session_id": value.sessionID]) }
    }

    func takes(for shotID: String) -> [PlanTake] { session?.takes.filter { $0.shotID == shotID }.sorted { $0.number > $1.number } ?? [] }

    var currentShot: CaptureShot? {
        guard let plan else { return nil }
        return plan.shots.first { $0.id == session?.currentShotID } ?? plan.shots.first
    }

    func status(of shotID: String) -> String {
        if let decision = session?.decisions[shotID] { return decision.status }
        guard let latest = takes(for: shotID).first else { return "pending" }
        return latest.evaluation?.keep == true ? "review" : "retake"
    }

    private func nextUndecided(after shotID: String?, in plan: CaptureTourManifest, _ value: CaptureTourSession) -> String? {
        let shots = plan.shots
        let start = shotID.flatMap { id in shots.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        let order = Array(shots[min(start, shots.count)...]) + Array(shots[..<min(start, shots.count)])
        return order.first { value.decisions[$0.id] == nil }?.id
    }

    private func commit(_ value: CaptureTourSession) {
        var value = value
        value.updatedAt = Date()
        session = value
        try? write(value, to: progressURL(value.tourID))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    // MARK: status for agents

    func statusJSON() -> String {
        guard let plan, let value = session else { return "{\"state\":\"idle\"}" }
        let dir = directory(plan.tourID)
        let takesDir = takesFolder(plan.tourID)
        let shots: [[String: Any]] = plan.shots.enumerated().map { index, shot in
            let takes = self.takes(for: shot.id)
            let decision = value.decisions[shot.id]
            let kept = decision?.take.flatMap { n in takes.first { $0.number == n } }
            func takeObject(_ take: PlanTake) -> [String: Any] {
                var object: [String: Any] = [
                    "take": take.number, "duration_s": (take.durationS * 10).rounded() / 10,
                    "files": take.files.map { dir.appendingPathComponent($0).path },
                    "record": dir.appendingPathComponent("\(takesDir)/\(shot.id)/take-\(take.number).json").path,
                ]
                if let e = take.evaluation {
                    object["verdict"] = e.verdict
                    object["score"] = e.score
                    object["summary"] = e.summary
                    object["issues"] = e.issues.map { ["severity": $0.severity, "text": $0.text, "fix": $0.fix] }
                }
                return object
            }
            let existing: [[String: Any]] = (shot.existing ?? []).map { item in
                var object: [String: Any] = ["source": item.source]
                if let v = item.captureID { object["capture_id"] = v }
                if let v = item.status { object["status"] = v }
                if let v = item.producedOn { object["produced_on"] = v }
                if let v = item.durationS { object["duration_s"] = v }
                if let v = existingURL(item.video)?.path { object["video"] = v }
                if let v = existingURL(item.preview)?.path { object["preview"] = v }
                if let v = existingURL(item.markcut)?.path { object["markcut"] = v }
                return object
            }
            return [
                "index": index + 1, "id": shot.id, "title": shot.title, "kind": shot.captureKind,
                "status": status(of: shot.id), "take_count": takes.count,
                "existing": existing, "uses_existing": decision?.status == "existing", "existing_capture": decision?.capture ?? NSNull(),
                "kept_take": kept.map(takeObject) ?? NSNull(),
                "latest_take": takes.first.map(takeObject) ?? NSNull(),
            ]
        }
        let kept = value.decisions.values.filter { $0.status == "kept" }.count
        let skipped = value.decisions.values.filter { $0.status == "skipped" }.count
        let usingExisting = value.decisions.values.filter { $0.status == "existing" }.count
        return Self.json([
            "state": value.state, "session_id": value.sessionID, "tour_id": plan.tourID, "title": plan.title,
            "plan_path": planURL(plan.tourID).path, "folder": dir.path, "page_url": RecordingPlanSite.pageURL.absoluteString,
            "current_shot": value.currentShotID ?? NSNull(),
            "shot_count": plan.shots.count, "kept": kept, "skipped": skipped, "using_existing": usingExisting,
            "remaining": max(0, plan.shots.count - kept - skipped - usingExisting),
            "shots": shots,
        ])
    }

    nonisolated static func json(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

enum CaptureTourTools {
    static func tools() -> [ToolDefinition] {
        let commands: [ToolDefinition] = [
            ToolDefinition(
                name: "tour.start",
                description: "Open a recording plan (录制计划) in Neo.app and show its panel. Pass plan_path (a <name>.rp.json plan file, opened where it is with <name>.progress.json and <name>.takes/ beside it; or a plan.json file), manifest (the plan JSON as a string) or tour_id (a plan saved earlier). Version 2 shots have kind screen|camera|screen_camera|voice, script lines, actions and target_duration_s. It opens the plan workshop page on the owner's Neo site (page_url, https://my.neo.qili2.com/recording-plan/), which shows the plan, existing footage, takes and evaluation and registers WebMCP tools (recording_plan_*) for an agent in WebHelm Design Mode; Neo.app records natively with a floating prompt panel left out of screen recordings. The owner records shot by shot; takes, their evaluation and feedback stay in the plan folder and in tour.status. Starting a plan with the same tour_id again keeps its takes. A plan_path named plan.json keeps its folder, so takes are saved next to it (for example a product's .market/recording next to .market/capture). A shot's existing list links footage that already exists (an automatic capture's preview, picture video and Markcut MD); the owner watches it in the panel and either uses it (status existing) or records a take.",
                parameters: schema([
                    "plan_path": stringProp("Absolute path to a .rp.json or plan.json file on this Mac"),
                    "manifest": stringProp("JSON-encoded plan"),
                    "tour_id": stringProp("ID of a plan saved earlier"),
                ])
            ) { args in
                guard case .object(let object) = args else { return "Error: arguments must be an object" }
                do {
                    if case .string(let id)? = object["tour_id"], object["manifest"] == nil, object["plan_path"] == nil {
                        try await MainActor.run { try CaptureTourStore.shared.open(tourID: id) }
                        return await MainActor.run { CaptureTourStore.shared.statusJSON() }
                    }
                    let data: Data
                    var folder: URL?
                    if case .string(let raw)? = object["manifest"] { data = Data(raw.utf8) }
                    else if case .string(let path)? = object["plan_path"] {
                        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                        guard url.pathExtension == "json" else { return "Error: plan_path must be a .json file" }
                        // A .rp.json plan file stays where it is, with its takes beside it.
                        if url.lastPathComponent.lowercased().hasSuffix(CaptureTourStore.planFileSuffix) {
                            _ = try await MainActor.run { try CaptureTourStore.shared.openFile(url) }
                            return await MainActor.run { CaptureTourStore.shared.statusJSON() }
                        }
                        data = try Data(contentsOf: url)
                        // A plan.json keeps its folder: takes go beside it.
                        if url.lastPathComponent == "plan.json" { folder = url.deletingLastPathComponent() }
                    } else { return "Error: pass plan_path, manifest or tour_id" }
                    let manifest = try JSONDecoder().decode(CaptureTourManifest.self, from: data)
                    _ = try await MainActor.run { [folder] in try CaptureTourStore.shared.start(manifest, folder: folder) }
                    return await MainActor.run { CaptureTourStore.shared.statusJSON() }
                } catch {
                    return "Error: \(error.localizedDescription)"
                }
            },
            ToolDefinition(
                name: "tour.status",
                description: "Progress of the open recording plan: every shot with its status (pending, review, retake, kept, skipped, existing), linked existing footage, take count, kept and latest take files, verdict, score, summary and feedback.",
                parameters: schema([:])
            ) { _ in await MainActor.run { CaptureTourStore.shared.statusJSON() } },
            ToolDefinition(
                name: "tour.update",
                description: "Replace the open plan's shots (add, edit, reorder, remove) with a full JSON-encoded plan that has the same tour_id. Takes already recorded are kept.",
                parameters: schema(["manifest": stringProp("JSON-encoded plan with the open tour_id")], required: ["manifest"])
            ) { args in
                guard case .object(let object) = args, case .string(let raw)? = object["manifest"] else {
                    return "Error: 'manifest' must be a JSON string"
                }
                do {
                    let manifest = try JSONDecoder().decode(CaptureTourManifest.self, from: Data(raw.utf8))
                    try await MainActor.run { try CaptureTourStore.shared.replacePlan(manifest) }
                    return await MainActor.run { CaptureTourStore.shared.statusJSON() }
                } catch { return "Error: \(error.localizedDescription)" }
            },
            ToolDefinition(
                name: "tour.reevaluate",
                description: "Transcribe a saved take of the open plan again from its file (whisper.cpp when installed, else Apple speech) and re-judge it. Returns the updated status.",
                parameters: schema(["shot_id": stringProp("Shot ID"),
                                    "take": .object(["type": .string("integer"), "description": .string("Take number")])],
                                   required: ["shot_id", "take"])
            ) { args in
                guard case .object(let object) = args, case .string(let shot)? = object["shot_id"] else {
                    return "Error: shot_id and take are required"
                }
                let number: Int
                switch object["take"] {
                case .int(let value)?: number = value
                case .double(let value)?: number = Int(value)
                case .string(let value)?: number = Int(value) ?? 0
                default: return "Error: take must be a number"
                }
                guard await CaptureTourStore.shared.reevaluate(shotID: shot, take: number) != nil else {
                    return "Error: no such take in the open plan"
                }
                return await MainActor.run { CaptureTourStore.shared.statusJSON() }
            },
            ToolDefinition(
                name: "tour.plans",
                description: "List recording plans saved on this Mac with shot and kept counts.",
                parameters: schema([:])
            ) { _ in
                await MainActor.run {
                    let store = CaptureTourStore.shared
                    return CaptureTourStore.json([
                        "folder": store.root.path,
                        "open": store.plan?.tourID ?? NSNull(),
                        "plans": store.listPlans().map { ["tour_id": $0.id, "title": $0.title, "shots": $0.shots, "kept": $0.kept,
                                                         "plan_path": store.planURL($0.id).path,
                                                         "folder": store.directory($0.id).path] },
                    ])
                }
            },
            ToolDefinition(
                name: "tour.cancel",
                description: "Close the open recording plan. Plans and takes stay on disk.",
                parameters: schema([:])
            ) { _ in
                await MainActor.run { CaptureTourStore.shared.cancel() }
                return "{\"state\":\"idle\"}"
            },
        ]
        return [CommandTool.facade(
            name: "tour",
            description: "Recording plans (录制计划): open a plan of shots for the owner to record in Neo.app, follow progress, evaluation and feedback, edit the plan, list plans, close.",
            commands: commands,
            commandName: CommandTool.stripPrefix("tour.")
        )]
    }

    private static func stringProp(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        var object: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
        ]
        if !required.isEmpty { object["required"] = .array(required.map(JSONValue.string)) }
        return .object(object)
    }
}
