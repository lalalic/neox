import AppKit
import Foundation

/// Remote decision suggestions are optional and never execute arbitrary actions.
/// Only short, non-sensitive state labels leave the Mac; window control stays local.
@available(macOS 14.0, *)
struct NeoSpriteJev: Sendable {
    static let keyRelativePath = "sprite/openrouter.key"
    static let model = "typesafe/jev-1.14"
    private let session: URLSession
    private let keyFile: URL
    private let endpoint: URL

    init(session: URLSession = .shared,
         keyFile: URL = NeoYPaths.serviceConfigDirectory.appendingPathComponent(keyRelativePath),
         endpoint: URL = URL(string: "https://openrouter.ai/api/alpha/decisions")!) {
        self.session = session
        self.keyFile = keyFile
        self.endpoint = endpoint
    }

    static func moodLabel(_ mood: NeoSpriteMood) -> String {
        switch mood {
        case .idle: return "idle"
        case .working: return "operation_active"
        case .healing: return "recovering"
        case .completed: return "operation_completed"
        case .attention: return "attention_needed"
        }
    }

    static func allowed(_ mood: NeoSpriteMood) -> [String: NeoSpritePose] {
        switch mood {
        case .idle: return ["stroll": .walk, "glide": .glide, "orbit": .orbit,
                            "hover": .hover, "rest": .idle]
        case .working: return ["focus": .working, "hover": .hover, "rest": .idle]
        case .healing: return ["pace": .recovering, "orbit": .orbit,
                               "hover": .hover, "rest": .idle]
        case .completed: return ["jump": .jump, "celebrate": .run,
                                 "twirl": .twirl, "hover": .hover]
        case .attention: return ["approach": .run, "signal": .wave, "hover": .hover]
        }
    }

    static func parseChoice(_ data: Data, mood: NeoSpriteMood) -> NeoSpritePose? {
        guard data.count <= 8192,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any],
              let gesture = answers["gesture"] as? [String: Any],
              gesture["type"] as? String == "choice",
              let choice = gesture["choice"] as? String,
              let confidence = gesture["confidence"] as? Double,
              confidence >= 0.3, confidence <= 1 else { return nil }
        return allowed(mood)[choice]
    }

    func choose(mood: NeoSpriteMood, prior: NeoSpritePose) async -> NeoSpritePose? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: keyFile.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
              let key = try? String(contentsOf: keyFile, encoding: .utf8)
                  .trimmingCharacters(in: .whitespacesAndNewlines), key.count >= 16 else { return nil }
        let descriptions: [String: String] = [
            "stroll": "Wander smoothly in every direction across the visible desktop",
            "rest": "Rest quietly and blink to avoid distraction",
            "focus": "Move hands slowly to show focused attention",
            "pace": "Move carefully in two dimensions while recovering",
            "jump": "Jump briefly in celebration",
            "celebrate": "Run excitedly along a two-dimensional route",
            "approach": "Move briskly across the desktop without chasing the pointer",
            "signal": "Wave hands to signal attention needed",
            "glide": "Float freely diagonally or vertically around the visible screen",
            "orbit": "Trace a small smooth elliptical path in two dimensions",
            "hover": "Stay in place while gently floating and observing",
            "twirl": "Rotate once in celebration without leaving the screen"
        ]
        let criteria = Self.allowed(mood).mapValues { _ in "" }.keys.reduce(into: [String: String]()) {
            $0[$1] = descriptions[$1] ?? ""
        }
        let body: [String: Any] = [
            "model": Self.model,
            "state": ["operation_state": Self.moodLabel(mood), "previous_gesture": String(describing: prior),
                      "character": "small non-interruptive Mac desktop robot"],
            "questions": ["gesture": ["type": "choice",
                "instructions": "Choose a safe, expressive reaction to this state. Avoid distracting the owner.",
                "criteria": criteria]]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 2.5
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("NeoSprite/1.0", forHTTPHeaderField: "X-OpenRouter-Title")
        request.httpBody = data
        do {
            let (payload, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return Self.parseChoice(payload, mood: mood)
        } catch { return nil }
    }
}
