import DuplexVoiceAVFoundation
import DuplexVoiceApple
import DuplexVoiceKit
import Foundation

/// Neo.app's one audio device owner, shared by Sprite speech and Listen & Talk
/// so echo cancellation hears exactly what the Sprite says. It is created
/// lazily and touches no audio hardware until something speaks or listens.
@MainActor
enum NeoVoiceAudio {
    static let io = AVAudioEngineVoiceIO()
}

/// Sprite speech on DuplexVoiceKit, the same speech queue Neo Mobile uses:
/// sentence merging, FIFO playback and interruption come from the package.
/// Separate `speak` calls play one after another, never on top of each other.
@MainActor
final class DuplexVoiceSynthesizer: VoiceSynthesizer {
    private let synthesis: any SpeechSynthesisProvider
    private let output: any SpeechAudioOutput
    private var tail: Task<Void, Never>?
    private var current: SpeechQueue?
    private var epoch = 0

    init(synthesis: any SpeechSynthesisProvider = AppleSpeechSynthesisProvider(),
         output: any SpeechAudioOutput = NeoVoiceAudio.io) {
        self.synthesis = synthesis
        self.output = output
    }

    static func language(for text: String) -> String {
        text.range(of: "[\\u4e00-\\u9fff]", options: .regularExpression) != nil ? "zh-CN" : "en-US"
    }

    func speak(_ text: String, completion: @escaping (Bool) -> Void) {
        let previous = tail
        let turn = epoch
        tail = Task { [weak self] in
            await previous?.value
            guard let self, turn == self.epoch else { completion(false); return }
            let queue = SpeechQueue(synthesis: self.synthesis, output: self.output,
                                    language: Self.language(for: text))
            self.current = queue
            var delivered = false
            do {
                try await queue.accept(sequence: 1, text: text)
                try await queue.complete()
                delivered = true
            } catch {
                delivered = false
            }
            if self.current === queue { self.current = nil }
            completion(delivered && turn == self.epoch)
        }
    }

    /// Stops what is playing and drops everything queued behind it, like
    /// `AVSpeechSynthesizer.stopSpeaking(at: .immediate)` did.
    func stop() {
        epoch += 1
        // Cut the sound now (barge-in); the queue then drops its tail.
        (output as? AVAudioEngineVoiceIO)?.stopPlayback()
        let queue = current
        current = nil
        let output = output
        Task {
            await queue?.interrupt()
            await output.stop()
        }
    }
}
