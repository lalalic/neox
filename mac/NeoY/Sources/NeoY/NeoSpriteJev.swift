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
        case .idle: return ["stroll": .walk, "rest": .idle]
        case .working: return ["focus": .working, "rest": .idle]
        case .healing: return ["pace": .recovering, "rest": .idle]
        case .completed: return ["jump": .jump, "celebrate": .run]
        case .attention: return ["approach": .run, "signal": .working]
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
            "stroll": "Walk gently along the bottom of the desktop",
            "rest": "Rest quietly and blink to avoid distraction",
            "focus": "Move hands slowly to show focused attention",
            "pace": "Pace gently while recovering",
            "jump": "Jump briefly in celebration",
            "celebrate": "Do a short excited run",
            "approach": "Run briefly to attract attention",
            "signal": "Wave hands to signal attention needed"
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
