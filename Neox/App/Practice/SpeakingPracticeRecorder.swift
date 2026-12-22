@preconcurrency import AVFoundation
import Foundation
import Speech

/// Front-camera + microphone recorder for one 口播 take. Writes a local .mov
/// with AVAssetWriter and feeds the same audio to live speech recognition so
/// the overlay can show captions, pace and filler counts while recording.
/// Nothing leaves the phone except, when on-device recognition is not
/// supported for the language, audio sent to Apple's speech service.
@MainActor
final class SpeakingPracticeRecorder: NSObject, ObservableObject {
    enum State: Equatable { case idle, preparing, ready, recording, finished(URL), failed(String) }
    @Published private(set) var state: State = .idle
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var level: Double = 0
    @Published private(set) var liveText = ""
    @Published private(set) var firstSpeechAt: Double?

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.neox.practice.capture", qos: .userInitiated)
    private let writerBox = WriterBox()
    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var timer: Timer?
    private var startedAt: Date?
    private var configured = false

    func prepare(language: String) async {
        guard state == .idle || isFailed else { return }
        state = .preparing
        guard await AVCaptureDevice.requestAccess(for: .video) else { return fail("需要相机权限：请在设置里允许 Neo 使用相机。") }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return fail("需要麦克风权限：请在设置里允许 Neo 使用麦克风。") }
        let speechOK = await Self.requestSpeechAuthorization()
        if speechOK { recognizer = SFSpeechRecognizer(locale: Locale(identifier: language == "en" ? "en-US" : "zh-CN")) }
        if !configured {
            guard configureSession() else { return fail("无法打开前置相机或麦克风。") }
            configured = true
        }
        let session = self.session
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { if !session.isRunning { session.startRunning() }; done.resume() }
        }
        state = .ready
    }

    /// Speech callbacks arrive on a background queue. Build them outside the
    /// main actor so Swift 6 does not trap on an isolation check, then hop
    /// back to the main actor explicitly.
    private nonisolated static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
    }

    private nonisolated static func liveHandler(for recorder: SpeakingPracticeRecorder) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak recorder] result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            let first = result.bestTranscription.segments.first?.timestamp
            Task { @MainActor [weak recorder] in
                guard let recorder, recorder.state == .recording else { return }
                recorder.liveText = text
                if recorder.firstSpeechAt == nil, let first, !text.isEmpty { recorder.firstSpeechAt = first }
            }
        }
    }

    private var isFailed: Bool { if case .failed = state { return true }; return false }

    private func configureSession() -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .hd1280x720
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let cameraInput = try? AVCaptureDeviceInput(device: camera), session.canAddInput(cameraInput),
              let mic = AVCaptureDevice.default(for: .audio),
              let micInput = try? AVCaptureDeviceInput(device: mic), session.canAddInput(micInput) else { return false }
        session.addInput(cameraInput)
        session.addInput(micInput)
        let video = AVCaptureVideoDataOutput()
        video.alwaysDiscardsLateVideoFrames = false
        let audio = AVCaptureAudioDataOutput()
        guard session.canAddOutput(video), session.canAddOutput(audio) else { return false }
        session.addOutput(video)
        session.addOutput(audio)
        video.setSampleBufferDelegate(self, queue: queue)
        audio.setSampleBufferDelegate(self, queue: queue)
        if let connection = video.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoMirroringSupported { connection.automaticallyAdjustsVideoMirroring = false; connection.isVideoMirrored = false }
        }
        return true
    }

    func start(to url: URL) {
        guard state == .ready else { return }
        try? FileManager.default.removeItem(at: url)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        if recognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        if let recognizer, recognizer.isAvailable {
            recognitionTask = recognizer.recognitionTask(with: request, resultHandler: Self.liveHandler(for: self))
        }
        liveText = ""
        firstSpeechAt = nil
        elapsed = 0
        writerBox.begin(url: url, speech: recognitionTask == nil ? nil : request)
        startedAt = Date()
        state = .recording
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let startedAt = self.startedAt, self.state == .recording else { return }
                self.elapsed = Date().timeIntervalSince(startedAt)
                self.level = self.writerBox.level
            }
        }
    }

    func stop() {
        guard state == .recording else { return }
        timer?.invalidate(); timer = nil
        recognitionTask?.finish()
        recognitionTask = nil
        writerBox.finish { [weak self] url in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let url { self.state = .finished(url) } else { self.fail("录制没有保存成功，请再试一次。") }
            }
        }
    }

    func cancel() {
        timer?.invalidate(); timer = nil
        recognitionTask?.cancel(); recognitionTask = nil
        writerBox.cancel()
        shutdown()
        state = .idle
    }

    func shutdown() {
        let session = self.session
        queue.async { if session.isRunning { session.stopRunning() } }
    }

    private func fail(_ message: String) { state = .failed(message) }
}

extension SpeakingPracticeRecorder: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        writerBox.append(sampleBuffer, isVideo: output is AVCaptureVideoDataOutput)
    }
}

/// Owned by the capture queue: all AVAssetWriter calls happen on that queue.
private final class WriterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var speech: SFSpeechAudioBufferRecognitionRequest?
    private var url: URL?
    private var started = false
    private var finishing = false
    private var _level: Double = 0

    var level: Double { lock.lock(); defer { lock.unlock() }; return _level }

    func begin(url: URL, speech: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); defer { lock.unlock() }
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 720, AVVideoHeightKey: 1280,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000],
        ])
        video.expectsMediaDataInRealTime = true
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96_000,
        ])
        audio.expectsMediaDataInRealTime = true
        guard writer.canAdd(video), writer.canAdd(audio) else { return }
        writer.add(video); writer.add(audio)
        self.writer = writer; videoInput = video; audioInput = audio
        self.speech = speech; self.url = url; started = false; finishing = false
    }

    func append(_ buffer: CMSampleBuffer, isVideo: Bool) {
        lock.lock(); defer { lock.unlock() }
        if !isVideo { updateLevel(buffer) }
        guard let writer, !finishing else { return }
        if !started {
            // Start the movie on the first video frame so audio never leads video.
            guard isVideo, writer.startWriting() else { return }
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(buffer))
            started = true
        }
        guard writer.status == .writing else { return }
        if isVideo {
            if videoInput?.isReadyForMoreMediaData == true { videoInput?.append(buffer) }
        } else {
            if audioInput?.isReadyForMoreMediaData == true { audioInput?.append(buffer) }
            speech?.appendAudioSampleBuffer(buffer)
        }
    }

    private func updateLevel(_ buffer: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(buffer),
              let format = CMSampleBufferGetFormatDescription(buffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0, asbd.mBitsPerChannel == 16 else { return }
        var length = 0
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
              let pointer else { return }
        let count = length / 2
        guard count > 0 else { return }
        let samples = UnsafeRawPointer(pointer).bindMemory(to: Int16.self, capacity: count)
        var sum: Double = 0
        for i in 0..<count { let v = Double(samples[i]) / 32768; sum += v * v }
        let db = 20 * log10(max(0.00001, (sum / Double(count)).squareRoot()))
        // Map -60...0 dBFS to 0...1 with light smoothing.
        let value = max(0, min(1, (db + 60) / 60))
        _level = _level * 0.6 + value * 0.4
    }

    func finish(_ done: @escaping @Sendable (URL?) -> Void) {
        lock.lock()
        finishing = true
        speech?.endAudio(); speech = nil
        guard let writer, started, writer.status == .writing, let url else {
            self.writer = nil
            lock.unlock()
            done(nil)
            return
        }
        videoInput?.markAsFinished(); audioInput?.markAsFinished()
        self.writer = nil
        lock.unlock()
        writer.finishWriting { done(writer.status == .completed ? url : nil) }
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        finishing = true
        speech?.endAudio(); speech = nil
        writer?.cancelWriting(); writer = nil
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
