import AVFoundation
import SwiftUI

struct SpeakingPracticeConfig: Identifiable, Equatable {
    struct Cue: Equatable { let title: String; let prompt: String; let seconds: Double }
    let id = UUID()
    let topic: String
    let language: String
    let seconds: Double
    let cues: [Cue]
    let points: [String]
    let counter: SpeakingPracticeLiveCounter
    let paceMin: Int
    let paceMax: Int
    let paceUnit: String

    /// Parses the bounded JSON strings the React bridge passed through.
    init?(payload: [String: Any]) {
        guard let topic = payload["topic"] as? String, !topic.isEmpty,
              let cuesJSON = (payload["cues"] as? String)?.data(using: .utf8),
              let cues = try? JSONSerialization.jsonObject(with: cuesJSON) as? [String: Any] else { return nil }
        let fillers = (payload["fillers"] as? String)?.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] } ?? []
        self.topic = String(topic.prefix(120))
        language = payload["language"] as? String == "en" ? "en" : "zh"
        seconds = min(180, max(15, (payload["seconds"] as? NSNumber)?.doubleValue ?? 60))
        self.cues = ((cues["sections"] as? [[String: Any]]) ?? []).prefix(8).map {
            Cue(title: String(($0["title"] as? String ?? "").prefix(40)), prompt: String(($0["prompt"] as? String ?? "").prefix(160)),
                seconds: ($0["seconds"] as? NSNumber)?.doubleValue ?? 0)
        }
        points = ((cues["points"] as? [String]) ?? []).prefix(8).map { String($0.prefix(160)) }
        counter = SpeakingPracticeLiveCounter(fillers: Array(fillers.prefix(40)).map { String($0.prefix(16)) }, english: language == "en")
        paceMin = (payload["paceMin"] as? NSNumber)?.intValue ?? 190
        paceMax = (payload["paceMax"] as? NSNumber)?.intValue ?? 280
        paceUnit = String((payload["paceUnit"] as? String ?? "").prefix(8))
    }

    func cueIndex(at elapsed: Double) -> Int {
        var edge = 0.0
        for (i, cue) in cues.enumerated() { edge += cue.seconds; if elapsed < edge { return i } }
        return max(0, cues.count - 1)
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// Full-screen front-camera take with live cues: the section to say now, a
/// timer against the target, live captions, pace and filler counts.
struct SpeakingPracticeRecordingView: View {
    let config: SpeakingPracticeConfig
    let fileURL: URL
    let onFinish: (URL) -> Void
    let onCancel: (String?) -> Void
    @StateObject private var recorder = SpeakingPracticeRecorder()
    @State private var countdown: Int?
    @State private var showPoints = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CapturePreview(session: recorder.session).ignoresSafeArea()
            VStack(spacing: 10) {
                header
                if !config.cues.isEmpty { cueCard }
                Spacer()
                if let countdown { Text("\(countdown)").font(.system(size: 96, weight: .heavy)).foregroundStyle(.white).shadow(radius: 8) }
                Spacer()
                if recorder.state == .recording { liveStats; caption }
                controls
            }
            .padding()
        }
        .statusBarHidden()
        .task { await recorder.prepare(language: config.language) }
        .onChange(of: recorder.state) { _, state in
            switch state {
            case .finished(let url): recorder.shutdown(); onFinish(url)
            case .failed(let message): recorder.shutdown(); onCancel(message)
            default: break
            }
        }
        .onChange(of: recorder.elapsed) { _, value in
            // Hard stop so a forgotten take cannot fill the phone.
            if value >= min(config.seconds * 2, 180) { recorder.stop() }
        }
        .onDisappear { if recorder.state == .recording || recorder.state == .ready { recorder.cancel() } }
        .accessibilityIdentifier("practiceRecordingView")
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text(config.topic).font(.headline).lineLimit(2)
                if recorder.state == .recording {
                    ProgressView(value: min(recorder.elapsed / config.seconds, 1))
                        .tint(recorder.elapsed > config.seconds * 1.15 ? .orange : recorder.elapsed >= config.seconds * 0.85 ? .green : .white)
                    Text("\(Self.clock(recorder.elapsed)) / \(Self.clock(config.seconds))").font(.caption.monospacedDigit())
                }
            }
            Spacer()
            Button { showPoints.toggle() } label: { Image(systemName: showPoints ? "text.badge.minus" : "text.badge.plus") }
                .accessibilityLabel(showPoints ? "隐藏提词" : "显示提词")
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder private var cueCard: some View {
        if showPoints {
            let index = config.cueIndex(at: recorder.state == .recording ? recorder.elapsed : 0)
            let cue = config.cues[index]
            VStack(alignment: .leading, spacing: 4) {
                Text("\(index + 1)/\(config.cues.count) · \(cue.title)").font(.subheadline.bold())
                Text(index < config.points.count ? config.points[index] : cue.prompt).font(.callout)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .padding(12)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier("practiceCue")
        }
    }

    private var liveStats: some View {
        let speaking = max(0, recorder.elapsed - (recorder.firstSpeechAt ?? recorder.elapsed))
        let pace = config.counter.pace(recorder.liveText, speakingSeconds: speaking)
        let fillers = config.counter.fillerCount(recorder.liveText)
        let paceColor: Color = pace == 0 ? .white : pace < config.paceMin ? .yellow : pace > config.paceMax ? .orange : .green
        return HStack(spacing: 10) {
            stat(pace == 0 ? "–" : "\(pace)", config.paceUnit.isEmpty ? "语速" : config.paceUnit, paceColor)
            stat("\(fillers)", "口头禅", fillers >= 3 ? .orange : .white)
            VStack(spacing: 3) {
                GeometryReader { geo in
                    Capsule().fill(.white.opacity(0.25)).overlay(alignment: .leading) {
                        Capsule().fill(recorder.level < 0.35 ? .yellow : .green).frame(width: geo.size.width * recorder.level)
                    }
                }.frame(height: 8)
                Text(recorder.level < 0.35 ? "大声一点" : "音量").font(.caption2)
            }
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("practiceLiveStats")
    }

    private func stat(_ value: String, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.title3.bold().monospacedDigit()).foregroundStyle(color)
            Text(label).font(.caption2)
        }.frame(minWidth: 64)
    }

    private var caption: some View {
        Text(String(recorder.liveText.suffix(40)))
            .font(.callout).foregroundStyle(.white).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 6)
    }

    @ViewBuilder private var controls: some View {
        HStack {
            Button("取消") { recorder.cancel(); onCancel(nil) }
                .buttonStyle(.bordered).tint(.white)
                .accessibilityIdentifier("practiceCancelRecording")
            Spacer()
            switch recorder.state {
            case .ready where countdown == nil:
                Button { Task { await countIn() } } label: { Label("开始", systemImage: "record.circle").frame(minWidth: 120) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .accessibilityIdentifier("practiceStartRecording")
            case .recording:
                Button { recorder.stop() } label: { Label("说完了", systemImage: "stop.fill").frame(minWidth: 120) }
                    .buttonStyle(.borderedProminent).tint(.red)
                    .accessibilityIdentifier("practiceStopRecording")
            case .preparing, .idle: ProgressView().tint(.white)
            default: EmptyView()
            }
        }
    }

    private func countIn() async {
        for n in stride(from: 3, through: 1, by: -1) {
            countdown = n
            try? await Task.sleep(for: .milliseconds(800))
        }
        countdown = nil
        recorder.start(to: fileURL)
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
