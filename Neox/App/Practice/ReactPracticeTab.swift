import AVKit
import SwiftUI

/// Local state for 口播 practice. Recordings stay in the app's Caches folder
/// (newest five kept); history keeps only scores, never audio or text.
@MainActor
final class SpeakingPracticeStore: ObservableObject {
    enum Phase: String { case idle, recording, analyzing, done, error }
    @Published var phase: Phase = .idle
    @Published var errorText = ""
    @Published var measurement: [String: Any]?
    @Published var coachTopic = ""
    @Published var coachScript = ""
    @Published var coachPoints: [String] = []
    @Published var coachError = ""
    @Published var coachGenerating = false
    @Published var feedbackAttempt = ""
    @Published var feedbackText = ""
    @Published var feedbackGenerating = false
    @Published private(set) var history: [[String: Any]] = []

    let directory: URL
    private let historyURL: URL

    init(fileManager: FileManager = .default) {
        directory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("speaking-practice", isDirectory: true)
        historyURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("speaking-practice/history.json")
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        history = (try? Data(contentsOf: historyURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
    }

    func recordingURL(_ attemptId: String) -> URL? {
        guard UUID(uuidString: attemptId) != nil else { return nil }
        return directory.appendingPathComponent(attemptId.lowercased() + ".mov")
    }

    func save(entryJSON: String) {
        guard let data = entryJSON.data(using: .utf8),
              let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = entry["id"] as? String, UUID(uuidString: id) != nil else { return }
        history.removeAll { $0["id"] as? String == id }
        history.insert(entry, at: 0)
        history = Array(history.prefix(30))
        persist()
    }

    func clearHistory() { history = []; persist() }

    private func persist() {
        guard let data = try? JSONSerialization.data(withJSONObject: history) else { return }
        try? data.write(to: historyURL, options: [.atomic, .completeFileProtection])
    }

    /// Keep the newest `keep` takes so practice cannot fill the phone.
    func pruneRecordings(keep: Int = 5) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = files.filter { $0.pathExtension == "mov" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for url in sorted.dropFirst(keep) { try? FileManager.default.removeItem(at: url) }
    }
}

private struct PracticePlayback: Identifiable { let id: String; let url: URL }

/// React Native owns the practice screens; Swift owns camera, microphone,
/// speech, on-device AI and files.
struct ReactPracticeTab: View {
    let isActive: Bool
    @ObservedObject private var runtime = NeoReactRuntime.shared
    @StateObject private var store = SpeakingPracticeStore()
    @StateObject private var coach = SpeakingPracticeCoach()
    @State private var session = UUID().uuidString
    @State private var reactUnsupported = false
    @State private var recording: (config: SpeakingPracticeConfig, attemptId: String)?
    @State private var playback: PracticePlayback?

    var body: some View {
        Group {
            if runtime.failed || reactUnsupported {
                NeoReactUnavailableView()
            } else if runtime.ready {
                NeoReactHost(screen: .practice, props: props, onUnsupported: { reactUnsupported = true })
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { runtime.start() }
        .onReceive(NotificationCenter.default.publisher(for: .init("NeoMobileReactAction"))) { handle($0) }
        .onChange(of: isActive) { _, active in if !active { coach.stopSpeaking() } }
        .fullScreenCover(isPresented: Binding(get: { recording != nil }, set: { if !$0 { recording = nil } })) {
            if let recording, let url = store.recordingURL(recording.attemptId) {
                SpeakingPracticeRecordingView(config: recording.config, fileURL: url, onFinish: { file in
                    self.recording = nil
                    analyze(file, attemptId: recording.attemptId, language: recording.config.language)
                }, onCancel: { message in
                    self.recording = nil
                    store.phase = message == nil ? .idle : .error
                    store.errorText = message ?? ""
                })
            }
        }
        .sheet(item: $playback) { item in
            VideoPlayer(player: AVPlayer(url: item.url)).ignoresSafeArea()
        }
    }

    private var props: [AnyHashable: Any] {
        [
            "session": session,
            "coach": ["available": coach.aiAvailable, "generating": store.coachGenerating, "topic": store.coachTopic,
                      "script": store.coachScript, "points": store.coachPoints, "error": store.coachError],
            "speaking": coach.speaking,
            "recording": ["phase": store.phase.rawValue, "error": store.errorText],
            "measurement": store.measurement as Any? ?? NSNull(),
            "aiFeedback": ["available": coach.aiAvailable, "generating": store.feedbackGenerating,
                           "attemptId": store.feedbackAttempt, "text": store.feedbackText],
            "history": store.history,
        ]
    }

    private func analyze(_ file: URL, attemptId: String, language: String) {
        store.phase = .analyzing
        Task {
            let snapshot = await SpeakingPracticeAnalyzer.analyze(url: file, attemptId: attemptId, language: language)
            store.measurement = snapshot
            store.phase = .done
            store.pruneRecordings()
        }
    }

    private func handle(_ event: Notification) {
        guard runtime.ready, !runtime.failed, !reactUnsupported, isActive,
              let info = event.userInfo, info["session"] as? String == session, info["area"] as? String == "practice",
              let action = info["action"] as? String else { return }
        let payload = info["payload"] as? [String: Any] ?? [:]
        switch action {
        case "generateScript":
            guard let topic = payload["topic"] as? String, !topic.isEmpty, !store.coachGenerating else { return }
            store.coachGenerating = true
            store.coachTopic = topic
            store.coachError = ""
            Task {
                do {
                    let draft = try await coach.script(topic: topic, language: payload["language"] as? String ?? "zh",
                        seconds: (payload["seconds"] as? NSNumber)?.intValue ?? 60, framework: payload["framework"] as? String ?? "")
                    store.coachScript = String(draft.script.prefix(4000))
                    store.coachPoints = Array(draft.points.prefix(8))
                } catch {
                    store.coachError = "示范稿没有写成：\(error.localizedDescription)"
                }
                store.coachGenerating = false
            }
        case "speak":
            guard let text = payload["text"] as? String, !text.isEmpty else { return }
            coach.speak(String(text.prefix(4000)), language: payload["language"] as? String ?? "zh")
        case "stopSpeaking":
            coach.stopSpeaking()
        case "startRecording":
            guard recording == nil, store.phase != .analyzing, let config = SpeakingPracticeConfig(payload: payload) else { return }
            coach.stopSpeaking()
            store.errorText = ""
            store.phase = .recording
            recording = (config, UUID().uuidString.lowercased())
        case "openPlayback":
            guard let id = payload["attemptId"] as? String, let url = store.recordingURL(id),
                  FileManager.default.fileExists(atPath: url.path) else { return }
            playback = PracticePlayback(id: id, url: url)
        case "aiFeedback":
            guard let summary = payload["summary"] as? String, !store.feedbackGenerating,
                  let attempt = store.measurement?["attemptId"] as? String else { return }
            store.feedbackGenerating = true
            store.feedbackAttempt = attempt
            store.feedbackText = ""
            Task {
                do { store.feedbackText = String(try await coach.feedback(summary: summary).prefix(4000)) }
                catch { store.feedbackText = "点评没有生成：\(error.localizedDescription)" }
                store.feedbackGenerating = false
            }
        case "saveAttempt":
            if let entry = payload["entry"] as? String { store.save(entryJSON: entry) }
        case "clearHistory":
            store.clearHistory()
        default:
            break
        }
    }
}
