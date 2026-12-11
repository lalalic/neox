import AppKit
import Foundation
import CryptoKit

/// Remote decision suggestions are optional and never execute arbitrary actions.
/// Only short, non-sensitive state labels leave the Mac; window control stays local.
@available(macOS 14.0, *)
struct NeoSpriteJev: Sendable {
    static let keyRelativePath = "data/identity/api-key"
    private static let tokens = NeoSpriteJevTokenCache()
    static let model = "typesafe/jev-1.14"
    private let session: URLSession
    private let keyFile: URL
    private let endpoint: URL

    init(session: URLSession = .shared,
         keyFile: URL = NeoYPaths.layout.home.appendingPathComponent(keyRelativePath),
         endpoint: URL = URL(string: "https://api.qili2.com/decision/v1/decisions")!) {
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

    struct Decision: Sendable {
        let pose: NeoSpritePose
        /// A snapshot-local candidate ID, never a provider-supplied coordinate.
        let targetID: String?
        /// Post-arrival action near the chosen UI object; never interacts with it.
        let arrival: NeoSpritePose?
    }

    static func parseDecision(_ data: Data, mood: NeoSpriteMood,
                              context: NeoSpriteScreenContext) -> Decision? {
        guard data.count <= 8192,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = root["answers"] as? [String: Any],
              let gesture = answers["gesture"] as? [String: Any],
              gesture["type"] as? String == "choice",
              let choice = gesture["choice"] as? String,
              let confidence = gesture["confidence"] as? Double,
              confidence >= 0.3, confidence <= 1,
              let pose = allowed(mood)[choice] else { return nil }
        var targetID: String?
        if let answer = answers["destination"] as? [String: Any],
           answer["type"] as? String == "choice",
           let id = answer["choice"] as? String,
           let likelihood = answer["confidence"] as? Double,
           likelihood >= 0.3, likelihood <= 1,
           context.choices[id] != nil && id != "wander" {
            targetID = id
        }
        var arrival: NeoSpritePose?
        if targetID != nil, let answer = answers["arrival"] as? [String: Any],
           answer["type"] as? String == "choice",
           let choice = answer["choice"] as? String,
           let likelihood = answer["confidence"] as? Double,
           (0.3...1.0).contains(likelihood) {
            arrival = Self.arrivals[choice]
        }
        if targetID != nil, arrival == nil { arrival = .observe }
        return Decision(pose: pose, targetID: targetID, arrival: arrival)
    }

    /// Compatibility helper for existing gesture-only tests.
    static func parseChoice(_ data: Data, mood: NeoSpriteMood) -> NeoSpritePose? {
        parseDecision(data, mood: mood,
                      context: .regions(visible: CGRect(x: 0, y: 0, width: 1280, height: 800)))?.pose
    }

    static let arrivals: [String: NeoSpritePose] = [
        "sit": .sit, "observe": .observe, "peek": .peek,
        "wave": .wave, "hover": .hover, "stand": .idle
    ]

    static func requestBody(mood: NeoSpriteMood, prior: NeoSpritePose,
                            context: NeoSpriteScreenContext) -> [String: Any] {
        let descriptions: [String: String] = [
            "stroll": "Wander gently in two dimensions around the desktop",
            "rest": "Rest quietly and blink to avoid distraction",
            "focus": "Move hands slowly to show focused attention",
            "pace": "Pace gently while recovering",
            "jump": "Jump briefly in celebration",
            "celebrate": "Do a short excited run",
            "approach": "Move quickly and safely to a chosen nearby area",
            "signal": "Wave hands to signal attention needed",
            "glide": "Glide diagonally or vertically through the desktop",
            "orbit": "Trace a local elliptical route",
            "hover": "Hover quietly at a chosen location",
            "twirl": "Twirl once in celebration"
        ]
        let gestures = Self.allowed(mood).keys.reduce(into: [String: String]()) {
            $0[$1] = descriptions[$1] ?? ""
        }
        return [
            "model": Self.model,
            "state": ["operation_state": Self.moodLabel(mood),
                      "previous_gesture": String(describing: prior),
                      "character": "small non-interruptive desktop robot",
                      "surface": "foreground UI: categorical roles and approximate regions only"],
            "questions": [
                "gesture": ["type": "choice",
                    "instructions": "Choose a safe expressive gesture; do not operate apps or obstruct the owner.",
                    "criteria": gestures],
                "destination": ["type": "choice",
                    "instructions": "Choose one safe screen region or visible foreground control to approach without clicking, typing, or covering it. Wander if distracting.",
                    "criteria": context.choices],
                "arrival": ["type": "choice",
                    "instructions": "Once next to the chosen object, decide how the character quietly reacts. Sitting or peeking beside a visible object is encouraged when appropriate. No clicking or typing.",
                    "criteria": [
                        "sit": "Sit down comfortably beside the chosen object",
                        "observe": "Stand and look toward the object with curiosity",
                        "peek": "Lean and peek around the object",
                        "wave": "Wave hello near the object",
                        "hover": "Hover quietly beside the object",
                        "stand": "Stand calmly next to the object"
                    ]]
            ]
        ]
    }

    func choose(mood: NeoSpriteMood, prior: NeoSpritePose,
                context: NeoSpriteScreenContext) async -> Decision? {
        let key: String
        if let configured = ProcessInfo.processInfo.environment["NEO_API_KEY"] {
            key = configured
        } else {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: keyFile.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
                  let stored = try? String(contentsOf: keyFile, encoding: .utf8)
                      .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            key = stored
        }
        guard key.utf8.count == 64,
              key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let access = await Self.tokens.accessToken(neoAPIKey: key, endpoint: endpoint,
                                                        session: session) else { return nil }
        let body = Self.requestBody(mood: mood, prior: prior, context: context)
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 4.0
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("sprite", forHTTPHeaderField: "X-Neo-Decision-Scope")
        request.httpBody = data
        do {
            let (payload, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return Self.parseDecision(payload, mood: mood, context: context)
        } catch { return nil }
    }
}

// Sprite can be re-created on every tick; this actor shares a short-lived,
// scope-bound token without persisting it or repeatedly sending the root key.
@available(macOS 14.0, *)
private actor NeoSpriteJevTokenCache {
    private var entries: [String: (access: String, expires: Date)] = [:]

    func accessToken(neoAPIKey: String, endpoint: URL, session: URLSession) async -> String? {
        let fingerprint = SHA256.hash(data: Data(neoAPIKey.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let cacheKey = endpoint.absoluteString + ":" + fingerprint
        if let cached = entries[cacheKey], cached.expires > Date() { return cached.access }
        var request = URLRequest(url: endpoint.deletingLastPathComponent().appendingPathComponent("token"))
        request.httpMethod = "POST"
        request.timeoutInterval = 4.0
        request.setValue("Bearer \(neoAPIKey)", forHTTPHeaderField: "Authorization")
        request.setValue("sprite", forHTTPHeaderField: "X-Neo-Decision-Scope")
        do {
            let (payload, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  payload.count <= 2048,
                  let value = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let token = value["access_token"] as? String,
                  token.hasPrefix("v1."), token.count < 1024,
                  let seconds = value["expires_in"] as? Int,
                  (60...3600).contains(seconds), value["scope"] as? String == "sprite" else { return nil }
            entries[cacheKey] = (token, Date().addingTimeInterval(TimeInterval(seconds - 60)))
            return token
        } catch { return nil }
    }
}
