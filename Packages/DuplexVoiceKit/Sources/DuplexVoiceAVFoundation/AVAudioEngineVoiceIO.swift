import AVFoundation
import DuplexVoiceKit
import Foundation

public enum AVAudioEngineVoiceIOError: Error, Sendable, Equatable {
    case invalidAudioFrame
    case conversionFailed
}

/// One `AVAudioEngine` owns both the microphone and speech playback, so the
/// platform voice-processing echo canceller hears exactly what is played.
///
/// - Playback works without the microphone: the input node is only touched
///   (and microphone permission only exercised) once capture is opened.
/// - Capture stays running across turns until `stopCapture()`, so a
///   hands-free host does not rebuild the audio graph between utterances.
/// - Opening capture while output-only playback is running rebuilds the graph
///   and cancels the phrase that is playing.
///
/// The host owns microphone and speech permissions. This type never asks.
@MainActor
public final class AVAudioEngineVoiceIO: SpeechAudioOutput {
    /// Mono float at 48 kHz; speech of any rate is resampled to it.
    public nonisolated static var playbackFormat: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    }

    public private(set) var voiceProcessingEnabled = false
    /// Speech volume, 0...1. Zero keeps the whole pipeline running silently.
    public var outputVolume: Float = 1 {
        didSet { engine?.mainMixerNode.outputVolume = outputVolume }
    }
    public var isCapturing: Bool { inputActive }

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var inputActive = false
    private var wantsInput = false
    private var activePlays = 0
    private var generation: UInt64 = 0
    private let fanout = CaptureFanout()

    public init() {}

    /// Starts (or reuses) microphone capture and returns a fresh frame stream.
    /// A previously opened stream is finished. Frames are mono PCM16 at the
    /// device's processed input rate.
    public func openCaptureStream() throws -> AsyncThrowingStream<AudioFrame, Error> {
        wantsInput = true
        if !inputActive { try rebuild(withInput: true) }
        return fanout.open()
    }

    /// Ends the current frame stream but keeps the microphone running.
    public func closeCaptureStream() { fanout.close() }

    /// Releases the microphone. Speech already playing is allowed to finish;
    /// the graph drops back to output-only once playback is idle.
    public func stopCapture() {
        wantsInput = false
        fanout.close()
        guard inputActive else { return }
        if activePlays == 0 { teardown() } else { engine?.inputNode.removeTap(onBus: 0) }
    }

    // MARK: SpeechAudioOutput

    public func play(_ audio: AsyncThrowingStream<AudioFrame, Error>) async throws {
        let token = generation
        activePlays += 1
        defer {
            activePlays -= 1
            if activePlays == 0 && !wantsInput && inputActive { teardown() }
        }
        let player = try ensurePlayer()
        let format = Self.playbackFormat
        var converter: PCMConverter?
        var last: PlaybackCompletion?
        for try await frame in audio {
            try Task.checkCancellation()
            guard token == generation else { throw CancellationError() }
            if converter == nil || converter?.matches(frame) == false {
                converter = try PCMConverter(frame: frame, output: format)
            }
            guard let buffer = try converter?.convert(frame), buffer.frameLength > 0 else { continue }
            let done = PlaybackCompletion()
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                                  completionHandler: Self.completionHandler(done))
            if !player.isPlaying { player.play() }
            last = done
        }
        guard let last else { return }
        await last.wait()
        guard token == generation else { throw CancellationError() }
    }

    public func stop() async { stopPlayback() }

    /// Synchronous stop for main-actor hosts (barge-in, user interruption).
    public func stopPlayback() {
        generation &+= 1
        player?.stop() // fires completion handlers for every scheduled buffer
    }

    // MARK: Graph

    private func ensurePlayer() throws -> AVAudioPlayerNode {
        if engine == nil { try rebuild(withInput: wantsInput) }
        guard let engine, let player else { throw AVAudioEngineVoiceIOError.conversionFailed }
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        return player
    }

    private func rebuild(withInput: Bool) throws {
        teardown()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        if withInput {
            let input = engine.inputNode
            do {
                try input.setVoiceProcessingEnabled(true)
                voiceProcessingEnabled = input.isVoiceProcessingEnabled
            } catch {
                // Some interfaces cannot do voice processing; keep listening.
                voiceProcessingEnabled = false
            }
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1_024, format: format,
                             block: Self.tapHandler(fanout))
        }
        engine.connect(player, to: engine.mainMixerNode, format: Self.playbackFormat)
        engine.mainMixerNode.outputVolume = outputVolume
        self.engine = engine
        self.player = player
        do {
            engine.prepare()
            try engine.start()
        } catch {
            teardown()
            throw error
        }
        inputActive = withInput
    }

    private func teardown() {
        guard let engine else { return }
        generation &+= 1
        if inputActive { engine.inputNode.removeTap(onBus: 0) }
        player?.stop()
        engine.stop()
        self.engine = nil
        self.player = nil
        inputActive = false
        voiceProcessingEnabled = false
    }

    // Callbacks run on Core Audio threads. Build them outside main-actor
    // isolation so Swift never assumes the main executor when they fire.
    private nonisolated static func tapHandler(_ fanout: CaptureFanout) -> AVAudioNodeTapBlock {
        { buffer, _ in
            if let frame = PCMConverter.monoPCM16(buffer) { fanout.yield(frame) }
        }
    }

    private nonisolated static func completionHandler(_ done: PlaybackCompletion)
        -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        { _ in done.signal() }
    }
}

/// Single-subscriber hand-off from the audio thread to the current turn.
final class CaptureFanout: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioFrame, Error>.Continuation?

    func open() -> AsyncThrowingStream<AudioFrame, Error> {
        var created: AsyncThrowingStream<AudioFrame, Error>.Continuation?
        let stream = AsyncThrowingStream<AudioFrame, Error>(bufferingPolicy: .bufferingNewest(200)) {
            created = $0
        }
        lock.lock()
        let previous = continuation
        continuation = created
        lock.unlock()
        previous?.finish()
        return stream
    }

    func close() {
        lock.lock()
        let previous = continuation
        continuation = nil
        lock.unlock()
        previous?.finish()
    }

    func yield(_ frame: AudioFrame) {
        lock.lock()
        let current = continuation
        lock.unlock()
        current?.yield(frame)
    }
}

/// Resumes one waiter when the last scheduled buffer has played (or the
/// player was stopped). Safe to signal before the waiter arrives.
final class PlaybackCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var waiter: CheckedContinuation<Void, Never>?

    func signal() {
        lock.lock()
        signalled = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if signalled {
                lock.unlock()
                continuation.resume()
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
}
