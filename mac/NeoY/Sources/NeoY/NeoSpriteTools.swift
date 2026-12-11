import AppKit
import Foundation

/// A single authenticated MCP surface for explicit, finite Sprite direction.
/// This is presentation control: it never operates third-party UI or starts a task.
enum NeoSpriteTools {
    enum Failure: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            if case .invalid(let message) = self { return message }
            return nil
        }
    }

    struct Directive {
        let gesture: NeoSpritePose?
        let region: String?
        let say: String?
        let seconds: Double

        static let gestures: [String: NeoSpritePose] = [
            "rest": .idle, "walk": .walk, "run": .run, "glide": .glide,
            "orbit": .orbit, "hover": .hover, "wave": .wave, "twirl": .twirl,
            "jump": .jump, "sit": .sit, "observe": .observe, "peek": .peek,
            "focus": .working, "pace": .recovering
        ]
        static let regions = ["upper-left", "upper-center", "upper-right",
                              "middle-left", "middle-center", "middle-right",
                              "lower-left", "lower-center", "lower-right"]

        init(_ args: JSONValue) throws {
            guard case .object(let input) = args else { throw Failure.invalid("args must be an object") }
            guard Set(input.keys).isSubset(of: ["gesture", "region", "say", "seconds"]) else {
                throw Failure.invalid("Unknown Sprite control argument")
            }
            if let value = input["gesture"] {
                guard case .string(let name) = value, let pose = Self.gestures[name] else {
                    throw Failure.invalid("Unknown gesture; use sprite help act")
                }
                gesture = pose
            } else { gesture = nil }
            if let value = input["region"] {
                guard case .string(let name) = value, Self.regions.contains(name) else {
                    throw Failure.invalid("region must be one of nine screen regions")
                }
                region = name
            } else { region = nil }
            if let value = input["say"] {
                guard case .string(let text) = value,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      text.utf8.count <= 2500 else {
                    throw Failure.invalid("say must be 1...2500 UTF-8 bytes")
                }
                say = text
            } else { say = nil }
            if let value = input["seconds"] {
                let number: Double
                switch value {
                case .int(let v): number = Double(v)
                case .double(let v): number = v
                default: throw Failure.invalid("seconds must be a number")
                }
                guard number.isFinite, (1...20).contains(number) else {
                    throw Failure.invalid("seconds must be between 1 and 20")
                }
                seconds = number
            } else { seconds = 8 }
            guard gesture != nil || region != nil || say != nil else {
                throw Failure.invalid("Supply gesture, region or say")
            }
        }
    }

    static func tools(controller: NeoSpriteController, voice: VoiceSessionController,
                      speechAllowed: Bool = true) -> [ToolDefinition] {
        let commands: [ToolDefinition] = [
            ToolDefinition(name: "sprite.act", description: "Direct Neo Sprite for 1–20 seconds, optionally speak (narrate/dictate) through the Mac, gesture, and move to a screen region at once. Animation and speech may overlap. Does not click, type, or take over other apps.",
                parameters: schema([
                    "gesture": ["type": .string("string"), "enum": .array(Directive.gestures.keys.sorted().map(JSONValue.string))],
                    "region": ["type": .string("string"), "enum": .array(Directive.regions.map(JSONValue.string))],
                    "say": ["type": .string("string"), "maxLength": .int(2500)],
                    "seconds": ["type": .string("number"), "minimum": .int(1), "maximum": .int(20)]
                ])) { args in
                    let directive = try Directive(args)
                    guard speechAllowed || directive.say == nil else {
                        throw Failure.invalid("Voice playback is disabled by the owner")
                    }
                    return try await MainActor.run {
                        let receipt = try controller.direct(directive)
                        if let text = directive.say { voice.speak(text) }
                        return encode(receipt.merging(["speech": directive.say == nil ? "not_requested" : "queued"], uniquingKeysWith: { _, newest in newest }))
                    }
                },
            ToolDefinition(name: "sprite.status", description: "Read whether Sprite is visible, active, speaking, and under time-limited agent direction; no private transcript or screen pixels.",
                parameters: schema([:])) { args in
                    try empty(args)
                    return await MainActor.run { encode(controller.directStatus()) }
                },
            ToolDefinition(name: "sprite.stop", description: "Stop the current agent-directed animation and route. Optional cancel_audio=true cancels synthesized speech only, never the submitted task.",
                parameters: schema(["cancel_audio": ["type": .string("boolean")]])) { args in
                    let input = try object(args, allowed: ["cancel_audio"])
                    var cancel = false
                    if let value = input["cancel_audio"] {
                        guard case .bool(let flag) = value else { throw Failure.invalid("cancel_audio must be boolean") }
                        cancel = flag
                    }
                    return await MainActor.run {
                        controller.stopDirect()
                        if cancel { voice.cancelAudio() }
                        return encode(["state":"stopped", "audio":cancel ? "cancelled" : "unchanged"])
                    }
                },
            ToolDefinition(name: "sprite.show", description: "Explicitly show the desktop Sprite without opening the microphone or stealing keyboard focus.",
                parameters: schema([:])) { args in
                    try empty(args)
                    return await MainActor.run {
                        controller.setEnabled(true)
                        return encode(controller.directStatus())
                    }
                },
            ToolDefinition(name: "sprite.hide", description: "Hide the Sprite; does not stop accepted tasks or microphone recording.",
                parameters: schema([:])) { args in
                    try empty(args)
                    return await MainActor.run {
                        controller.stopDirect()
                        controller.setEnabled(false)
                        return encode(controller.directStatus())
                    }
                }
        ]
        return [CommandTool.facade(name: "sprite", description: "Control the native Neo Sprite directly: narrate/dictate speech, animate, approach a bounded screen region, inspect state, or stop. Owner-respecting and non-activating; use act with say+gesture+region for simultaneous performance.",
                commands: commands, commandName: CommandTool.stripPrefix("sprite."))]
    }

    @MainActor
    static func register(on server: MCPServer, controller: NeoSpriteController,
                         voice: VoiceSessionController, speechAllowed: Bool = true) {
        server.register(tools: tools(controller: controller, voice: voice,
                                     speechAllowed: speechAllowed), protected: true)
    }

    private static func object(_ args: JSONValue, allowed: Set<String>) throws -> [String: JSONValue] {
        guard case .object(let value) = args, Set(value.keys).isSubset(of: allowed) else {
            throw Failure.invalid("Unexpected Sprite arguments")
        }
        return value
    }
    private static func empty(_ args: JSONValue) throws {
        _ = try object(args, allowed: [])
    }
    private static func schema(_ fields: [String: [String: JSONValue]]) -> JSONValue {
        .object(["type": .string("object"),
                 "properties": .object(fields.mapValues(JSONValue.object)),
                 "additionalProperties": .bool(false)])
    }
    private static func encode(_ value: [String:String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let result = String(data: data, encoding: .utf8) else { return "{}" }
        return result
    }
}
