import AVFoundation
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional on-device AI coach (Apple Intelligence Foundation Models, iOS 26+)
/// and the text-to-speech sample reading. Everything runs on the phone; when
/// the model is unavailable the JS plan still coaches with its framework.
@MainActor
final class SpeakingPracticeCoach: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var speaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    var aiAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    func script(topic: String, language: String, seconds: Int, framework: String) async throws -> (script: String, points: [String]) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let zh = language != "en"
            let length = zh ? "约 \(seconds * 230 / 60) 个汉字" : "about \(seconds * 145 / 60) words"
            let session = LanguageModelSession(instructions: zh
                ? "你是一位口播教练。用自然、口语化、适合对着镜头说的中文写示范稿，短句，不用书面语，不用表情符号。"
                : "You are a speaking coach. Write natural, conversational English to be said to a camera. Short sentences, no emoji.")
            let prompt = zh
                ? "主题：\(topic)。时长 \(seconds) 秒，\(length)。结构：\(framework)。写一篇可以直接念的口播稿，并给出 3 到 5 个很短的要点（每个不超过 15 字），按说的顺序排列。"
                : "Topic: \(topic). Length: \(seconds) seconds, \(length). Structure: \(framework). Write a script that can be read aloud, plus 3 to 5 very short talking points in speaking order."
            let response = try await session.respond(to: prompt, generating: PracticeScriptDraft.self)
            return (response.content.script.trimmingCharacters(in: .whitespacesAndNewlines),
                    response.content.points.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        }
        #endif
        throw CoachError.unavailable
    }

    func feedback(summary: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let session = LanguageModelSession(instructions: """
                你是一位温和但直接的口播教练。下面是一次练习的测量结果和转写文字（JSON）。
                用中文回答，不超过 180 字：先说一个做得好的地方，再指出最值得改的一点，
                最后把转写里的一句话改写成更有力的说法。不要编造测量里没有的数字。
                """)
            return try await session.respond(to: summary).content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        throw CoachError.unavailable
    }

    func speak(_ text: String, language: String) {
        synthesizer.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: language == "en" ? "en-US" : "zh-CN")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
        speaking = false
    }

    // Delegate callbacks may arrive off the main thread; hop explicitly.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.speaking = false }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.speaking = false }
    }

    enum CoachError: LocalizedError {
        case unavailable
        var errorDescription: String? { "这台手机上的 Apple 智能暂时不可用。" }
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
@Generable
struct PracticeScriptDraft {
    @Guide(description: "The full script to be read aloud to the camera.")
    var script: String
    @Guide(description: "Three to five very short talking points, in speaking order.")
    var points: [String]
}
#endif
