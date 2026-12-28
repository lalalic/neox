import AVFoundation
import AppKit
import RecordingPlanKit
import SwiftUI

/// Owns the recording-plan window, the floating prompt panel and the take
/// recorder. The plan window shows the list, progress, evaluation and
/// feedback; the prompt panel is left out of screen recordings.
@MainActor
final class RecordingPlanController: NSObject, NSWindowDelegate {
    let store: CaptureTourStore
    let recorder: PlanTakeRecorder
    private var window: NSWindow?
    private var panel: NSPanel?

    init(store: CaptureTourStore = .shared) {
        self.store = store
        recorder = PlanTakeRecorder(store: store)
    }

    func showPlan() {
        guard #available(macOS 14.0, *) else { return }
        if window == nil {
            let root = RecordingPlanView(controller: self, store: store, recorder: recorder)
            let value = NSWindow(contentViewController: NSHostingController(rootView: root))
            value.title = "录制计划"
            value.setContentSize(NSSize(width: 1040, height: 720))
            value.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            value.isReleasedWhenClosed = false
            value.setFrameAutosaveName("NeoRecordingPlanWindow")
            value.delegate = self
            if value.frame.origin == .zero { value.center() }
            window = value
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        recorder.reset()
        panel?.orderOut(nil)
        window?.orderOut(nil)
    }

    /// Open the prompt panel for one shot. Screen shots hide the plan window
    /// so the screen is free; the panel stays out of the recording.
    func record(_ shotID: String) {
        guard #available(macOS 14.0, *), let shot = store.plan?.shots.first(where: { $0.id == shotID }) else { return }
        store.select(shotID)
        showPanel()
        if shot.recordsScreen { window?.orderOut(nil) }
        let language = store.plan?.speechLanguage ?? "zh"
        Task { await recorder.prepare(shot, language: language) }
    }

    func startTake() {
        let ids = [panel?.windowNumber, window?.windowNumber].compactMap { $0 }.filter { $0 > 0 }.map { CGWindowID($0) }
        Task { await recorder.begin(excluding: ids) }
    }

    func stopTake() { Task { await recorder.stop() } }

    func keepAndNext() {
        guard let take = recorder.lastTake else { return }
        store.keep(shotID: take.shotID, take: take.number)
        next()
    }

    func skipAndNext() {
        guard let shot = recorder.shot else { return }
        store.skip(shotID: shot.id)
        next()
    }

    private func next() {
        if store.session?.state == "completed" { backToPlan(); return }
        guard let shot = store.currentShot else { backToPlan(); return }
        record(shot.id)
    }

    func retake() {
        guard let shot = recorder.shot else { return }
        record(shot.id)
    }

    func backToPlan() {
        recorder.reset()
        panel?.orderOut(nil)
        showPlan()
    }

    private func showPanel() {
        guard #available(macOS 14.0, *) else { return }
        if panel == nil {
            let root = RecordingPromptView(controller: self, store: store, recorder: recorder)
            let value = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            value.contentViewController = NSHostingController(rootView: root)
            value.title = "录制提词"
            value.isFloatingPanel = true
            value.level = .floating
            value.hidesOnDeactivate = false
            value.isReleasedWhenClosed = false
            value.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            value.sharingType = .none
            value.delegate = self
            if let screen = NSScreen.main?.visibleFrame {
                value.setFrame(NSRect(x: screen.maxX - 440, y: screen.maxY - 600, width: 420, height: 580), display: false)
            }
            panel = value
        }
        panel?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === panel { recorder.reset() }
    }

    func revealFolder() {
        guard let plan = store.plan else { return }
        NSWorkspace.shared.activateFileViewerSelecting([store.directory(plan.tourID)])
    }

    func open(_ take: PlanTake) {
        guard let path = take.files.first, let url = store.url(forRelative: path) else { return }
        NSWorkspace.shared.open(url)
    }

    func reveal(_ take: PlanTake) {
        let urls = take.files.compactMap { store.url(forRelative: $0) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
}

enum PlanText {
    static func kind(_ kind: String) -> String {
        switch kind {
        case "screen": "录屏"
        case "screen_camera": "录屏+镜头"
        case "voice": "旁白"
        default: "镜头"
        }
    }
    static func kindSymbol(_ kind: String) -> String {
        switch kind {
        case "screen": "display"
        case "screen_camera": "rectangle.inset.bottomright.filled"
        case "voice": "mic"
        default: "video"
        }
    }
    static func status(_ status: String) -> (String, String, Color) {
        switch status {
        case "kept": ("已过", "checkmark.circle.fill", .green)
        case "skipped": ("跳过", "forward.circle", .secondary)
        case "review": ("待确认", "hand.thumbsup.circle", .blue)
        case "retake": ("要重录", "arrow.counterclockwise.circle", .orange)
        default: ("待录", "circle", .secondary)
        }
    }
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Plan window

@available(macOS 14.0, *)
struct RecordingPlanView: View {
    let controller: RecordingPlanController
    @ObservedObject var store: CaptureTourStore
    @ObservedObject var recorder: PlanTakeRecorder
    @State private var selection: String?
    @State private var plans: [CaptureTourStore.PlanSummary] = []

    var body: some View {
        Group {
            if let plan = store.plan, let session = store.session {
                VStack(spacing: 0) {
                    header(plan, session)
                    Divider()
                    HSplitView {
                        shotList(plan).frame(minWidth: 280, idealWidth: 320, maxWidth: 420)
                        detail(plan).frame(minWidth: 480)
                    }
                }
            } else {
                emptyState
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .onAppear {
            plans = store.listPlans()
            selection = selection ?? store.session?.currentShotID
        }
        .onChange(of: store.session?.currentShotID) { _, value in if let value { selection = value } }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("录制计划").font(.largeTitle.bold())
            Text("按计划一条一条录：每条写好要说的话和要操作的画面，录完马上告诉你过还是重来。\nagent 可以用 Neo 的 tour.start 打开一份计划，也可以在下面打开已经保存的。")
                .foregroundStyle(.secondary)
            if plans.isEmpty {
                Text("还没有保存的计划。").foregroundStyle(.secondary)
            } else {
                ForEach(plans) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.title).font(.headline)
                            Text("\(item.shots) 条 · 已过 \(item.kept)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("打开") { try? store.open(tourID: item.id) }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                }
            }
            Spacer()
        }
        .padding(28)
    }

    private func header(_ plan: CaptureTourManifest, _ session: CaptureTourSession) -> some View {
        let kept = session.decisions.values.filter { $0.status == "kept" }.count
        let skipped = session.decisions.values.filter { $0.status == "skipped" }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                TextField("计划名称", text: Binding(get: { plan.title }, set: { store.updateTitle($0) }))
                    .textFieldStyle(.plain).font(.title2.bold())
                Spacer()
                Menu("切换计划") {
                    ForEach(store.listPlans()) { item in
                        Button("\(item.title)（\(item.kept)/\(item.shots)）") { try? store.open(tourID: item.id) }
                    }
                    Divider()
                    Button("关闭这份计划") { store.cancel() }
                }.fixedSize()
                Button { controller.revealFolder() } label: { Label("素材文件夹", systemImage: "folder") }
                if session.state != "completed", let current = store.currentShot {
                    Button { controller.record(current.id) } label: { Label("录下一条", systemImage: "record.circle") }
                        .buttonStyle(.borderedProminent).tint(.red)
                        .keyboardShortcut("r", modifiers: [.command])
                        .disabled(recorder.isBusy)
                }
            }
            ProgressView(value: Double(kept + skipped), total: Double(max(1, plan.shots.count)))
            Text(session.state == "completed"
                 ? "全部录完了：过了 \(kept) 条，跳过 \(skipped) 条。素材在素材文件夹里，可以拿去拼片。"
                 : "已过 \(kept) / \(plan.shots.count)，跳过 \(skipped)。下一条：\(store.currentShot?.title ?? "")")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
    }

    private func shotList(_ plan: CaptureTourManifest) -> some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(Array(plan.shots.enumerated()), id: \.element.id) { index, shot in
                    row(index, shot).tag(shot.id)
                        .contextMenu {
                            Button("录这一条") { controller.record(shot.id) }
                            Button("在后面加一条") { selection = store.addShot(after: shot.id) }
                            Button("删除这一条", role: .destructive) { store.deleteShot(shot.id) }
                        }
                }
                .onMove { store.moveShots(from: $0, to: $1) }
            }
            Divider()
            HStack {
                Button { selection = store.addShot(after: selection) } label: { Image(systemName: "plus") }
                Button { if let selection { store.deleteShot(selection) } } label: { Image(systemName: "minus") }
                    .disabled(selection == nil || plan.shots.count < 2)
                Spacer()
                Text("拖动可以排序").font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func row(_ index: Int, _ shot: CaptureShot) -> some View {
        let status = PlanText.status(store.status(of: shot.id))
        let takes = store.takes(for: shot.id)
        return HStack(spacing: 8) {
            Image(systemName: status.1).foregroundStyle(status.2)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(index + 1). \(shot.title)").lineLimit(2)
                HStack(spacing: 6) {
                    Label(PlanText.kind(shot.captureKind), systemImage: PlanText.kindSymbol(shot.captureKind))
                    if let p = shot.priority { Text(p) }
                    Text(status.0)
                    if !takes.isEmpty { Text("\(takes.count) 遍") }
                    if let score = takes.first?.evaluation?.score { Text("\(score) 分") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if store.session?.currentShotID == shot.id { Image(systemName: "arrowtriangle.left.fill").foregroundStyle(.red).font(.caption2) }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func detail(_ plan: CaptureTourManifest) -> some View {
        if let id = selection, let shot = plan.shots.first(where: { $0.id == id }) {
            ShotDetailView(controller: controller, store: store, recorder: recorder, shot: shot).id(shot.id)
        } else {
            Text("在左边选一条").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@available(macOS 14.0, *)
struct ShotDetailView: View {
    let controller: RecordingPlanController
    @ObservedObject var store: CaptureTourStore
    @ObservedObject var recorder: PlanTakeRecorder
    @State var shot: CaptureShot
    @State private var actionsText = ""
    @State private var transcriptFor: String?

    init(controller: RecordingPlanController, store: CaptureTourStore, recorder: PlanTakeRecorder, shot: CaptureShot) {
        self.controller = controller
        self.store = store
        self.recorder = recorder
        _shot = State(initialValue: shot)
        _actionsText = State(initialValue: (shot.actions ?? []).joined(separator: "\n"))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                editor
                HStack {
                    Button { controller.record(shot.id) } label: { Label("录这一条", systemImage: "record.circle") }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(recorder.isBusy)
                    if store.session?.decisions[shot.id] == nil {
                        Button("跳过这一条") { store.skip(shotID: shot.id) }
                    } else {
                        Button("重新打开") { store.reopen(shotID: shot.id) }
                    }
                    Spacer()
                }
                takes
            }
            .padding(18)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("标题", text: $shot.title).font(.title3.bold()).textFieldStyle(.plain)
                .onChange(of: shot.title) { _, _ in save() }
            HStack(spacing: 16) {
                Picker("类型", selection: $shot.kind) {
                    Text("录屏").tag("screen")
                    Text("录屏+镜头").tag("screen_camera")
                    Text("镜头").tag("camera")
                    Text("旁白").tag("voice")
                    if shot.kind == "talking_head" { Text("镜头（旧）").tag("talking_head") }
                }
                .frame(maxWidth: 220)
                .onChange(of: shot.kind) { _, _ in save() }
                Stepper(value: Binding(get: { shot.targetDurationS ?? 0 }, set: { shot.targetDurationS = $0 > 0 ? $0 : nil; save() }),
                        in: 0...600, step: 5) {
                    Text(shot.targetDurationS.map { "目标 \(Int($0)) 秒" } ?? "不限时长")
                }
            }
            Text("台词（一行一句）").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: Binding(get: { shot.script ?? "" }, set: { shot.script = $0.isEmpty ? nil : $0; save() }))
                .font(.body).frame(minHeight: 90).scrollContentBackground(.hidden)
                .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            Text("画面操作（一行一步）").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $actionsText)
                .font(.body).frame(minHeight: 70).scrollContentBackground(.hidden)
                .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                .onChange(of: actionsText) { _, value in
                    let lines = value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    shot.actions = lines.isEmpty ? nil : lines
                    save()
                }
            TextField("开录前的准备（可选）", text: Binding(get: { shot.setup ?? "" }, set: { shot.setup = $0.isEmpty ? nil : $0; save() }),
                      axis: .vertical)
                .lineLimit(1...4)
        }
    }

    private var takes: some View {
        let list = store.takes(for: shot.id)
        let kept = store.session?.decisions[shot.id]?.take
        return VStack(alignment: .leading, spacing: 10) {
            Text(list.isEmpty ? "还没有录" : "录过 \(list.count) 遍").font(.headline)
            ForEach(list) { take in
                TakeCard(take: take, kept: kept == take.number, showTranscript: transcriptFor == take.id,
                         onTranscript: { transcriptFor = transcriptFor == take.id ? nil : take.id },
                         onPlay: { controller.open(take) }, onReveal: { controller.reveal(take) },
                         onKeep: { store.keep(shotID: shot.id, take: take.number, advance: false) })
            }
        }
    }

    private func save() { store.updateShot(shot) }
}

@available(macOS 14.0, *)
struct TakeCard: View {
    let take: PlanTake
    let kept: Bool
    let showTranscript: Bool
    let onTranscript: () -> Void
    let onPlay: () -> Void
    let onReveal: () -> Void
    let onKeep: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("第 \(take.number) 遍").font(.subheadline.bold())
                Text("\(PlanText.clock(take.durationS)) · \(take.createdAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                if let e = take.evaluation {
                    Text(e.keep ? "过" : "重来").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill((e.keep ? Color.green : Color.orange).opacity(0.2)))
                    Text("\(e.score) 分").font(.caption.monospacedDigit())
                }
                if kept { Label("已选用", systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green) }
                Spacer()
                Button("播放", action: onPlay)
                Button("在 Finder 显示", action: onReveal)
                if !kept { Button("用这一遍", action: onKeep) }
            }
            .buttonStyle(.link)
            if let e = take.evaluation { EvaluationDetail(evaluation: e) }
            if let text = take.transcript, !text.isEmpty {
                Button(showTranscript ? "收起识别文字" : "看识别文字", action: onTranscript).buttonStyle(.link).font(.caption)
                if showTranscript { Text(text).font(.callout).textSelection(.enabled).foregroundStyle(.secondary) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
    }
}

@available(macOS 14.0, *)
struct EvaluationDetail: View {
    let evaluation: TakeEvaluation
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(evaluation.summary).font(.callout)
            ForEach(Array(evaluation.issues.enumerated()), id: \.offset) { _, issue in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: issue.severity == "must" ? "exclamationmark.circle.fill" : "lightbulb")
                        .foregroundStyle(issue.severity == "must" ? .red : .orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(issue.text).font(.callout)
                        Text(issue.fix).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !evaluation.strengths.isEmpty {
                Text("做得好的：" + evaluation.strengths.joined(separator: " ")).font(.caption).foregroundStyle(.green)
            }
        }
    }
}

// MARK: - Prompt panel

@available(macOS 14.0, *)
struct RecordingPromptView: View {
    let controller: RecordingPlanController
    @ObservedObject var store: CaptureTourStore
    @ObservedObject var recorder: PlanTakeRecorder

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let shot = recorder.shot {
                header(shot)
                switch recorder.phase {
                case .preparing:
                    ProgressView("正在准备麦克风和画面…")
                case .ready:
                    ready(shot)
                case .countdown(let n):
                    Text("\(n)").font(.system(size: 96, weight: .heavy)).frame(maxWidth: .infinity)
                    Text("准备好就开口").frame(maxWidth: .infinity).foregroundStyle(.secondary)
                case .recording:
                    recording(shot)
                case .finishing:
                    ProgressView("正在保存和评价这一条…")
                case .review:
                    review(shot)
                case .failed(let message):
                    Text(message).foregroundStyle(.red)
                    Button("回到计划") { controller.backToPlan() }
                case .idle:
                    EmptyView()
                }
            } else {
                Text("没有在录的镜头").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 420)
    }

    private func header(_ shot: CaptureShot) -> some View {
        let shots = store.plan?.shots ?? []
        let index = (shots.firstIndex { $0.id == shot.id } ?? 0) + 1
        return VStack(alignment: .leading, spacing: 2) {
            Text("第 \(index)/\(shots.count) 条 · \(PlanText.kind(shot.captureKind))").font(.caption).foregroundStyle(.secondary)
            Text(shot.title).font(.headline).lineLimit(2)
        }
    }

    private func ready(_ shot: CaptureShot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let session = recorder.cameraSession { PlanCameraPreview(session: session).frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 8)) }
            if let setup = shot.setup, !setup.isEmpty { Label(setup, systemImage: "wrench.and.screwdriver").font(.callout) }
            steps(shot, current: nil)
            if !shot.scriptLines.isEmpty {
                Text("要说的话").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(shot.scriptLines.enumerated()), id: \.offset) { i, line in Text("\(i + 1). \(line)").font(.callout) }
            }
            if shot.recordsScreen { Text("这个提词窗口不会被录进去。").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button { controller.startTake() } label: { Label("开始（3 秒倒数）", systemImage: "record.circle") }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.return, modifiers: [])
                Button("跳过") { controller.skipAndNext() }
                Button("回到计划") { controller.backToPlan() }
            }
        }
    }

    private func steps(_ shot: CaptureShot, current: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let actions = shot.actions, !actions.isEmpty {
                Text("画面操作").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(actions.enumerated()), id: \.offset) { i, action in
                    Text("\(i + 1). \(action)").font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func recording(_ shot: CaptureShot) -> some View {
        let lines = shot.scriptLines
        let progress = SpeechMetrics.scriptProgress(lines: lines, transcript: recorder.liveText, language: recorder.language)
        let target = shot.targetDurationS ?? 0
        let speaking = max(0, recorder.elapsed - (recorder.firstSpeechAt ?? recorder.elapsed))
        let pace = SpeechMetrics.pace(recorder.liveText, speakingSeconds: speaking, language: recorder.language)
        let fillers = SpeechMetrics.fillers(recorder.liveText, language: recorder.language).interjections
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(.red).frame(width: 10, height: 10)
                Text(target > 0 ? "\(PlanText.clock(recorder.elapsed)) / \(PlanText.clock(target))" : PlanText.clock(recorder.elapsed))
                    .font(.title3.monospacedDigit())
                Spacer()
                Button { controller.stopTake() } label: { Label("停止", systemImage: "stop.fill") }
                    .buttonStyle(.borderedProminent).tint(.red).keyboardShortcut(.space, modifiers: [])
            }
            if target > 0 {
                ProgressView(value: min(recorder.elapsed / target, 1))
                    .tint(recorder.elapsed > target * 1.2 ? .orange : recorder.elapsed >= target * 0.8 ? .green : .accentColor)
            }
            if !lines.isEmpty {
                Text(lines[progress.current]).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                if progress.current + 1 < lines.count {
                    Text(lines[progress.current + 1]).font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("台词 \(progress.current + 1)/\(lines.count)").font(.caption).foregroundStyle(.secondary)
            }
            steps(shot, current: nil)
            if !recorder.hint.isEmpty {
                Label(recorder.hint, systemImage: "exclamationmark.bubble").font(.headline).foregroundStyle(.orange)
            }
            HStack(spacing: 14) {
                if !shot.recordsScreen { stat(pace == 0 ? "–" : "\(pace)", SpeechMetrics.paceUnit(recorder.language)) }
                stat("\(fillers)", "嗯/呃")
                VStack(alignment: .leading, spacing: 3) {
                    GeometryReader { geo in
                        Capsule().fill(.secondary.opacity(0.25)).overlay(alignment: .leading) {
                            Capsule().fill(recorder.level < 0.3 ? .yellow : .green).frame(width: geo.size.width * recorder.level)
                        }
                    }.frame(height: 8)
                    Text(recorder.level < 0.3 ? "音量偏小" : "音量").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if !recorder.liveText.isEmpty {
                Text(String(recorder.liveText.suffix(60))).font(.callout).foregroundStyle(.secondary).lineLimit(3)
            } else if !recorder.speechAvailable {
                Text("语音识别没有打开，录完没法核对台词。").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.title3.bold().monospacedDigit())
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func review(_ shot: CaptureShot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let take = recorder.lastTake, let e = take.evaluation {
                HStack {
                    Image(systemName: e.keep ? "checkmark.circle.fill" : "arrow.counterclockwise.circle.fill")
                        .font(.largeTitle).foregroundStyle(e.keep ? .green : .orange)
                    VStack(alignment: .leading) {
                        Text(e.keep ? "这一条过了" : "建议重来").font(.title2.bold())
                        Text("\(e.score) 分 · 第 \(take.number) 遍 · \(PlanText.clock(take.durationS))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                EvaluationDetail(evaluation: e)
                HStack {
                    if e.keep {
                        Button { controller.keepAndNext() } label: { Label("保留，录下一条", systemImage: "checkmark") }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [])
                        Button("再录一遍") { controller.retake() }
                    } else {
                        Button { controller.retake() } label: { Label("重录这一条", systemImage: "arrow.counterclockwise") }
                            .buttonStyle(.borderedProminent).tint(.orange).keyboardShortcut(.return, modifiers: [])
                        Button("还是用这一遍") { controller.keepAndNext() }
                    }
                }
                HStack {
                    Button("播放") { controller.open(take) }
                    Button("回到计划") { controller.backToPlan() }
                }.buttonStyle(.link)
            }
        }
    }
}

struct PlanCameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.wantsLayer = true
        view.layer = layer
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) { nsView.layer?.frame = nsView.bounds }
}
