@preconcurrency import AVFoundation
import AppKit
import CoreMedia
import Foundation
import RecordingPlanKit
import ScreenCaptureKit
import Speech

/// Microphone tap shared by every capture path: live level, loudness per
/// 0.5 s, peak, and the audio feed for live speech recognition. Called on
/// capture queues; all state is behind a lock.
final class PlanAudioTap: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var _level = 0.0
    private var windowSquares = 0.0
    private var windowSamples = 0
    private var windowSeconds = 0.0
    private var loudness: [Double] = []
    private var peak = -120.0
    private var active = false

    func begin() {
        lock.lock(); defer { lock.unlock() }
        loudness = []; peak = -120; windowSquares = 0; windowSamples = 0; windowSeconds = 0; active = true
    }

    func end() { lock.lock(); active = false; request = nil; lock.unlock() }

    func setRequest(_ value: SFSpeechAudioBufferRecognitionRequest?) { lock.lock(); request = value; lock.unlock() }

    var level: Double { lock.lock(); defer { lock.unlock() }; return _level }

    func snapshot() -> (loudness: [Double], peak: Double) {
        lock.lock(); defer { lock.unlock() }
        return (loudness, peak)
    }

    func consume(_ buffer: CMSampleBuffer) {
        guard let format = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return }
        var squares = 0.0, count = 0, maxValue = 0.0
        var blockBuffer: CMBlockBuffer?
        var listSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(buffer, bufferListSizeNeededOut: &listSize, bufferListOut: nil,
            bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        if listSize > 0 {
            let raw = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { raw.deallocate() }
            let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
            if CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(buffer, bufferListSizeNeededOut: nil, bufferListOut: list,
                bufferListSize: listSize, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blockBuffer) == noErr {
                let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
                for audio in UnsafeMutableAudioBufferListPointer(list) {
                    guard let data = audio.mData else { continue }
                    if isFloat && asbd.mBitsPerChannel == 32 {
                        let n = Int(audio.mDataByteSize) / 4
                        let p = data.bindMemory(to: Float.self, capacity: n)
                        for i in 0..<n { let v = Double(p[i]); squares += v * v; maxValue = max(maxValue, abs(v)) }
                        count += n
                    } else if !isFloat && asbd.mBitsPerChannel == 16 {
                        let n = Int(audio.mDataByteSize) / 2
                        let p = data.bindMemory(to: Int16.self, capacity: n)
                        for i in 0..<n { let v = Double(p[i]) / 32768; squares += v * v; maxValue = max(maxValue, abs(v)) }
                        count += n
                    } else if !isFloat && asbd.mBitsPerChannel == 32 {
                        let n = Int(audio.mDataByteSize) / 4
                        let p = data.bindMemory(to: Int32.self, capacity: n)
                        for i in 0..<n { let v = Double(p[i]) / 2_147_483_648; squares += v * v; maxValue = max(maxValue, abs(v)) }
                        count += n
                    }
                }
            }
        }
        let frames = Double(CMSampleBufferGetNumSamples(buffer))
        let seconds = asbd.mSampleRate > 0 ? frames / asbd.mSampleRate : 0
        lock.lock()
        defer { lock.unlock() }
        request?.appendAudioSampleBuffer(buffer)
        guard count > 0 else { return }
        let db = 20 * log10(max(0.000_01, (squares / Double(count)).squareRoot()))
        _level = _level * 0.6 + max(0, min(1, (db + 60) / 60)) * 0.4
        guard active else { return }
        peak = max(peak, 20 * log10(max(0.000_01, maxValue)))
        windowSquares += squares; windowSamples += count; windowSeconds += seconds
        if windowSeconds >= 0.5 {
            loudness.append(20 * log10(max(0.000_01, (windowSquares / Double(max(1, windowSamples))).squareRoot())))
            windowSquares = 0; windowSamples = 0; windowSeconds = 0
        }
    }
}

/// Transcribes a saved take. whisper.cpp (whisper-cli + ffmpeg + a ggml
/// model in ~/.cache/whisper-cpp) when installed, because it is far more
/// accurate for Chinese mixed with product names; otherwise Apple's speech
/// recogniser on the file. Returns nil when neither produced text.
enum PlanFileTranscriber {
    struct Result { var text: String; var segments: [TakeMeasurement.Segment]; var engine: String }

    static func transcribe(_ url: URL, language: String) async -> Result? {
        if let result = await Task.detached(priority: .userInitiated, operation: { whisper(url, language: language) }).value,
           !result.text.isEmpty { return result }
        return await apple(url, language: language)
    }

    private static func tool(_ name: String) -> String? {
        ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func whisperModel() -> String? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/whisper-cpp", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let preferred = ["ggml-large-v3-turbo.bin", "ggml-large-v3.bin", "ggml-medium.bin", "ggml-small.bin", "ggml-base.bin"]
        let pick = preferred.first(where: names.contains) ?? names.filter { $0.hasPrefix("ggml-") && $0.hasSuffix(".bin") }.sorted().first
        return pick.map { dir.appendingPathComponent($0).path }
    }

    private static func run(_ path: String, _ arguments: [String], timeout: TimeInterval) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if process.isRunning { process.terminate(); return false }
        return process.terminationStatus == 0
    }

    private static func whisper(_ url: URL, language: String) -> Result? {
        guard let cli = tool("whisper-cli"), let ffmpeg = tool("ffmpeg"), let model = whisperModel() else { return nil }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("neo-take-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let wav = work.appendingPathComponent("take.wav").path
        let out = work.appendingPathComponent("take").path
        guard run(ffmpeg, ["-v", "error", "-y", "-i", url.path, "-vn", "-ac", "1", "-ar", "16000", wav], timeout: 120),
              run(cli, ["-m", model, "-l", language == "en" ? "en" : "zh", "-np", "-oj", "-of", out, "-f", wav], timeout: 600),
              let data = try? Data(contentsOf: URL(fileURLWithPath: out + ".json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = object["transcription"] as? [[String: Any]] else { return nil }
        var segments: [TakeMeasurement.Segment] = []
        for item in items {
            let text = (item["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let offsets = item["offsets"] as? [String: Any]
            let from = (offsets?["from"] as? Double ?? 0) / 1000
            let to = (offsets?["to"] as? Double ?? 0) / 1000
            segments.append(.init(t: from, d: max(0, to - from), text: text))
        }
        let text = segments.map(\.text).joined(separator: language == "en" ? " " : "")
        return Result(text: text, segments: segments, engine: "whisper.cpp")
    }

    @MainActor
    private static func apple(_ url: URL, language: String) async -> Result? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "en" ? "en-US" : "zh-CN")),
              recognizer.isAvailable else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if #available(macOS 13.0, *) { request.addsPunctuation = true }
        final class Box: @unchecked Sendable { var done = false; var task: SFSpeechRecognitionTask? }
        let box = Box()
        return await withCheckedContinuation { (finish: CheckedContinuation<Result?, Never>) in
            box.task = recognizer.recognitionTask(with: request) { result, error in
                guard !box.done, result?.isFinal == true || error != nil else { return }
                box.done = true
                guard let result else { finish.resume(returning: nil); return }
                let segments = result.bestTranscription.segments.map {
                    TakeMeasurement.Segment(t: $0.timestamp, d: $0.duration, text: $0.substring)
                }
                finish.resume(returning: Result(text: result.bestTranscription.formattedString, segments: segments, engine: "apple"))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
                guard !box.done else { return }
                box.done = true
                box.task?.cancel()
                finish.resume(returning: nil)
            }
        }
    }
}

/// Live speech recognition for one take. Server recognition stops after about
/// a minute, so without on-device support the request is renewed every 50 s.
@MainActor
final class PlanLiveSpeech {
    private(set) var available = false
    private(set) var onDevice = false
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var generation = 0
    private var offset = 0.0
    private var committedText = ""
    private var committedSegments: [TakeMeasurement.Segment] = []
    private var currentText = ""
    private var currentSegments: [TakeMeasurement.Segment] = []
    private var finalReceived = false
    private weak var tap: PlanAudioTap?

    var text: String { committedText + currentText }
    var segments: [TakeMeasurement.Segment] { committedSegments + currentSegments }

    nonisolated static func authorize() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
    }

    func start(language: String, tap: PlanAudioTap) {
        self.tap = tap
        committedText = ""; committedSegments = []; currentText = ""; currentSegments = []; offset = 0
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "en" ? "en-US" : "zh-CN"))
        available = SFSpeechRecognizer.authorizationStatus() == .authorized && recognizer?.isAvailable == true
        onDevice = recognizer?.supportsOnDeviceRecognition == true
        if available { begin(at: 0) }
    }

    func tick(elapsed: Double) {
        guard available, !onDevice, elapsed - offset >= 50 else { return }
        commitCurrent()
        task?.finish()
        begin(at: elapsed)
    }

    func finish() async {
        guard available, task != nil else { return }
        request?.endAudio()
        tap?.setRequest(nil)
        let deadline = Date().addingTimeInterval(2.5)
        while !finalReceived, Date() < deadline { try? await NeoYSleep.sleep(for: .milliseconds(100)) }
        task?.cancel()
        task = nil
        commitCurrent()
    }

    func cancel() {
        task?.cancel(); task = nil; request = nil; tap?.setRequest(nil)
    }

    private func commitCurrent() {
        committedText += currentText
        committedSegments += currentSegments
        currentText = ""; currentSegments = []
    }

    private func begin(at elapsed: Double) {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if #available(macOS 13.0, *) { request.addsPunctuation = true }
        if onDevice { request.requiresOnDeviceRecognition = true }
        generation += 1
        offset = elapsed
        finalReceived = false
        self.request = request
        tap?.setRequest(request)
        task = recognizer.recognitionTask(with: request, resultHandler: Self.handler(self, generation: generation, offset: elapsed))
    }

    private nonisolated static func handler(_ owner: PlanLiveSpeech, generation: Int, offset: Double)
        -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak owner] result, error in
            let text = result?.bestTranscription.formattedString
            let segments = result?.bestTranscription.segments.map {
                TakeMeasurement.Segment(t: offset + $0.timestamp, d: $0.duration, text: $0.substring)
            }
            let isFinal = result?.isFinal == true || error != nil
            Task { @MainActor [weak owner] in
                guard let owner, owner.generation == generation else { return }
                if let text { owner.currentText = text }
                if let segments { owner.currentSegments = segments }
                if isFinal { owner.finalReceived = true }
            }
        }
    }
}

/// Records the main display and the microphone into one MOV (macOS 15+),
/// leaving out the given windows (the teleprompter and the plan panel).
@available(macOS 15.0, *)
final class PlanScreenCapture: NSObject, SCStreamOutput, SCRecordingOutputDelegate, @unchecked Sendable {
    private let tap: PlanAudioTap
    private let queue = DispatchQueue(label: "neo.recording-plan.screen-audio")
    private var stream: SCStream?
    private var recording: SCRecordingOutput?
    private let lock = NSLock()
    private var finished: CheckedContinuation<Void, Error>?
    private var didFinish = false
    private var failure: Error?

    init(tap: PlanAudioTap) { self.tap = tap }

    func start(to url: URL, excluding windowIDs: [CGWindowID]) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = NSScreen.main?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            throw RecordingPlanError.invalid("没有可以录的显示器")
        }
        let excluded = content.windows.filter { windowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 5
        configuration.showsCursor = true
        configuration.capturesAudio = false
        configuration.captureMicrophone = true
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        let recordingConfiguration = SCRecordingOutputConfiguration()
        recordingConfiguration.outputURL = url
        recordingConfiguration.outputFileType = .mov
        let output = SCRecordingOutput(configuration: recordingConfiguration, delegate: self)
        try stream.addRecordingOutput(output)
        self.stream = stream
        recording = output
        try await stream.startCapture()
    }

    func stop() async throws {
        guard let stream else { return }
        try? await stream.stopCapture()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            lock.lock()
            if didFinish { lock.unlock(); if let failure { done.resume(throwing: failure) } else { done.resume() }; return }
            finished = done
            lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [weak self] in self?.complete(nil) }
        }
        self.stream = nil
        recording = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .microphone { tap.consume(sampleBuffer) }
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) { complete(nil) }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) { complete(error) }

    private func complete(_ error: Error?) {
        lock.lock()
        guard !didFinish else { lock.unlock(); return }
        didFinish = true
        failure = error
        let done = finished
        finished = nil
        lock.unlock()
        if let done { if let error { done.resume(throwing: error) } else { done.resume() } }
    }
}

/// Camera and/or microphone into a MOV with AVCaptureMovieFileOutput; the
/// microphone also feeds the tap when `listen` is set.
final class PlanAVCapture: NSObject, AVCaptureFileOutputRecordingDelegate, AVCaptureAudioDataOutputSampleBufferDelegate,
    @unchecked Sendable {
    let session = AVCaptureSession()
    private let movie = AVCaptureMovieFileOutput()
    private let audioData = AVCaptureAudioDataOutput()
    private let queue = DispatchQueue(label: "neo.recording-plan.av")
    private let tap: PlanAudioTap?
    private let lock = NSLock()
    private var finished: CheckedContinuation<Double, Never>?
    private var result: Double?

    init(video: Bool, audio: Bool, listen: Bool, tap: PlanAudioTap) throws {
        self.tap = listen ? tap : nil
        super.init()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if video {
            session.sessionPreset = .high
            guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else { throw RecordingPlanError.invalid("找不到可用的摄像头") }
            session.addInput(input)
        }
        if audio {
            guard let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic),
                  session.canAddInput(input) else { throw RecordingPlanError.invalid("找不到可用的麦克风") }
            session.addInput(input)
        }
        guard session.canAddOutput(movie) else { throw RecordingPlanError.invalid("无法录制视频") }
        session.addOutput(movie)
        if listen, audio, session.canAddOutput(audioData) {
            audioData.setSampleBufferDelegate(self, queue: queue)
            session.addOutput(audioData)
        }
    }

    func startPreview() async {
        let session = self.session
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { if !session.isRunning { session.startRunning() }; done.resume() }
        }
    }

    func record(to url: URL) {
        try? FileManager.default.removeItem(at: url)
        movie.startRecording(to: url, recordingDelegate: self)
    }

    /// Stops recording and returns the recorded duration in seconds.
    func stop() async -> Double {
        guard movie.isRecording else { return 0 }
        return await withCheckedContinuation { (done: CheckedContinuation<Double, Never>) in
            lock.lock()
            if let result { lock.unlock(); done.resume(returning: result); return }
            finished = done
            lock.unlock()
            movie.stopRecording()
        }
    }

    func shutdown() {
        let session = self.session
        queue.async { if session.isRunning { session.stopRunning() } }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        let seconds = CMTimeGetSeconds(output.recordedDuration)
        lock.lock()
        result = seconds.isFinite ? max(0, seconds) : 0
        let done = finished
        finished = nil
        let value = result ?? 0
        lock.unlock()
        done?.resume(returning: value)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        tap?.consume(sampleBuffer)
    }
}

/// Records one take of one shot: screen, camera, both, or voice, with live
/// prompts, then evaluates it and stores it in the plan folder.
@MainActor
final class PlanTakeRecorder: ObservableObject {
    enum Phase: Equatable { case idle, preparing, ready, countdown(Int), recording, finishing, review, failed(String) }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var shot: CaptureShot?
    @Published private(set) var elapsed = 0.0
    @Published private(set) var level = 0.0
    @Published private(set) var liveText = ""
    @Published private(set) var firstSpeechAt: Double?
    @Published private(set) var lastTake: PlanTake?
    @Published private(set) var cameraSession: AVCaptureSession?
    @Published var hint = ""

    private(set) var language = "zh"
    private let store: CaptureTourStore
    private let tap = PlanAudioTap()
    private let speech = PlanLiveSpeech()
    private var screen: AnyObject?
    private var av: PlanAVCapture?
    private var files: (number: Int, main: URL, camera: URL?, relative: [String])?
    private var startedAt: Date?
    private var timer: Timer?

    init(store: CaptureTourStore = .shared) { self.store = store }

    var isBusy: Bool {
        switch phase { case .preparing, .countdown, .recording, .finishing: true; default: false }
    }

    var speechAvailable: Bool { speech.available }

    /// Ask for permissions and open the camera preview when the shot needs it.
    func prepare(_ shot: CaptureShot, language: String) async {
        guard !isBusy else { return }
        cancel()
        self.shot = shot
        self.language = language
        lastTake = nil
        liveText = ""; elapsed = 0; hint = ""
        phase = .preparing
        if shot.recordsScreen {
            guard #available(macOS 15.0, *) else { return fail("录屏加麦克风需要 macOS 15 或更新的系统。") }
            if !CGPreflightScreenCaptureAccess() {
                CGRequestScreenCaptureAccess()
                return fail("需要屏幕录制权限：在系统设置 → 隐私与安全 → 屏幕录制里打开 Neo，再开始。")
            }
        }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            return fail("需要麦克风权限：在系统设置 → 隐私与安全 → 麦克风里打开 Neo。")
        }
        if shot.recordsCamera, !(await AVCaptureDevice.requestAccess(for: .video)) {
            return fail("需要摄像头权限：在系统设置 → 隐私与安全 → 摄像头里打开 Neo。")
        }
        _ = await PlanLiveSpeech.authorize()
        do {
            if shot.captureKind != "screen" {
                // Screen+camera: the screen file carries the microphone.
                let both = shot.captureKind == "screen_camera"
                let capture = try PlanAVCapture(video: shot.recordsCamera, audio: !both, listen: !both, tap: tap)
                await capture.startPreview()
                av = capture
                cameraSession = shot.recordsCamera ? capture.session : nil
            }
        } catch { return fail(error.localizedDescription) }
        phase = .ready
    }

    /// Count in, then record. `excluding` are window numbers left out of a
    /// screen recording.
    func begin(excluding windowIDs: [CGWindowID]) async {
        guard phase == .ready, let shot else { return }
        do { files = try store.nextTakeFiles(for: shot) } catch { return fail(error.localizedDescription) }
        for n in stride(from: 3, through: 1, by: -1) {
            phase = .countdown(n)
            try? await NeoYSleep.sleep(for: .milliseconds(800))
            if phase != .countdown(n) { return }
        }
        guard let files else { return }
        tap.begin()
        speech.start(language: language, tap: tap)
        do {
            if shot.recordsScreen, #available(macOS 15.0, *) {
                let capture = PlanScreenCapture(tap: tap)
                try await capture.start(to: files.main, excluding: windowIDs)
                screen = capture
                if let camera = files.camera { av?.record(to: camera) }
            } else {
                av?.record(to: files.main)
            }
        } catch {
            speech.cancel(); tap.end()
            return fail("录制没有开始：\(error.localizedDescription)")
        }
        startedAt = Date()
        elapsed = 0
        firstSpeechAt = nil
        phase = .recording
        store.setRecording(true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
    }

    private func tick() {
        guard phase == .recording, let startedAt, let shot else { return }
        elapsed = Date().timeIntervalSince(startedAt)
        level = tap.level
        speech.tick(elapsed: elapsed)
        liveText = speech.text
        if firstSpeechAt == nil, let first = speech.segments.first?.t, !liveText.isEmpty { firstSpeechAt = first }
        hint = liveHint(shot)
        // A forgotten take must not fill the disk.
        let limit = min(900, max(120, (shot.targetDurationS ?? 60) * 4))
        if elapsed >= limit { Task { await stop() } }
    }

    private func liveHint(_ shot: CaptureShot) -> String {
        if level < 0.3 && elapsed > 3 && !shot.scriptLines.isEmpty { return "大声一点" }
        let fillers = SpeechMetrics.fillers(liveText, language: language).interjections
        if fillers >= 3 && Double(fillers) / max(elapsed / 60, 0.25) >= 5 { return "口头禅有点多，停一下再说" }
        if !shot.recordsScreen, let first = firstSpeechAt, elapsed - first >= 8 {
            let pace = SpeechMetrics.pace(liveText, speakingSeconds: elapsed - first, language: language)
            let range = SpeechMetrics.paceRange(language)
            if pace > Int(Double(range.upperBound) * 1.12) { return "慢一点" }
            if pace > 0 && pace < Int(Double(range.lowerBound) * 0.85) { return "可以再紧凑一点" }
        }
        if let target = shot.targetDurationS, target > 0, elapsed > target * 1.5 { return "已经超时了，可以收尾" }
        return ""
    }

    func stop() async {
        guard phase == .recording, let shot, let files else { return }
        phase = .finishing
        timer?.invalidate(); timer = nil
        var duration = elapsed
        var failure: String?
        if #available(macOS 15.0, *), let capture = screen as? PlanScreenCapture {
            do { try await capture.stop() } catch { failure = error.localizedDescription }
            if files.camera != nil, let av { _ = await av.stop() }
        } else if let av {
            duration = await av.stop()
        }
        screen = nil
        await speech.finish()
        var transcript = speech.text
        var segments = speech.segments
        // The live recogniser can return nothing (on-device zh especially), so
        // judge the take on a transcription of the saved file when possible.
        if FileManager.default.fileExists(atPath: files.main.path),
           let full = await PlanFileTranscriber.transcribe(files.main, language: language), !full.text.isEmpty {
            transcript = full.text
            segments = full.segments
        }
        let audio = tap.snapshot()
        tap.end()
        av?.shutdown(); av = nil; cameraSession = nil
        store.setRecording(false)
        guard failure == nil, FileManager.default.fileExists(atPath: files.main.path) else {
            return fail("这一条没有保存下来：\(failure ?? "文件没有生成")")
        }
        if #available(macOS 13.0, *), let seconds = try? await AVURLAsset(url: files.main).load(.duration).seconds,
           seconds.isFinite, seconds > 0 { duration = seconds }
        let measurement = TakeMeasurement(durationS: duration, transcript: transcript, segments: segments,
                                          loudnessDB: audio.loudness, peakDB: audio.peak > -119 ? audio.peak : nil,
                                          speechAvailable: speech.available || !transcript.isEmpty, onDeviceSpeech: speech.onDevice)
        let evaluation = TakeEvaluator.evaluate(measurement, shot: shot, language: language)
        lastTake = store.addTake(shot: shot, number: files.number, files: files.relative, measurement: measurement, evaluation: evaluation)
        // Prepare the copy the plan page plays, so it is ready when opened.
        let main = files.main
        Task { _ = await RecordingPlanWebCopy.ensure(main) }
        self.files = nil
        phase = .review
    }

    /// Stop everything and delete an unfinished take.
    func cancel() {
        timer?.invalidate(); timer = nil
        let wasRecording = phase == .recording || phase == .finishing
        speech.cancel(); tap.end()
        if #available(macOS 15.0, *), let capture = screen as? PlanScreenCapture { Task { try? await capture.stop() } }
        screen = nil
        if let av { Task { _ = await av.stop(); av.shutdown() } }
        av = nil; cameraSession = nil
        if wasRecording, let files { for url in [files.main] + (files.camera.map { [$0] } ?? []) { try? FileManager.default.removeItem(at: url) } }
        if wasRecording { store.setRecording(false) }
        files = nil
        if case .failed = phase {} else { phase = .idle }
    }

    func reset() { cancel(); phase = .idle; shot = nil; lastTake = nil }

    private func fail(_ message: String) {
        av?.shutdown(); av = nil; cameraSession = nil
        phase = .failed(message)
    }
}
