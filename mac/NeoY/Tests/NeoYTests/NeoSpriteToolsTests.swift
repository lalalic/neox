import AppKit
import XCTest
@testable import NeoY

@MainActor
final class NeoSpriteToolsTests: XCTestCase {
    private final class ProbeSynthesizer: VoiceSynthesizer {
        var spoken: [String] = []
        var stops = 0
        func speak(_ text: String, completion: @escaping (Bool) -> Void) {
            spoken.append(text)
        }
        func stop() { stops += 1 }
    }

    func testRightClickMenuOwnsSpriteSettingsWithoutVoiceWindow() {
        let voice = VoiceSessionController(synthesizer: ProbeSynthesizer())
        let controller = NeoSpriteController(voice: voice, onOpenSetup: {}, onListen: {})
        let storedZoom = UserDefaults.standard.object(forKey: NeoSpriteController.zoomKey)
        UserDefaults.standard.removeObject(forKey: NeoSpriteController.zoomKey)
        defer { if let storedZoom { UserDefaults.standard.set(storedZoom, forKey: NeoSpriteController.zoomKey) } }
        let menu = controller.contextMenu()
        let titles = menu.items.map(\.title)
        XCTAssertEqual(titles, [
            "Start Listening", "Autonomous Roaming", "Screen-Aware Targets",
            "Open Neo Setup…", "Sprite Size (100%)", "Reset Sprite Position", "Hide Neo Sprite",
        ])
        XCTAssertFalse(titles.contains("Listen & Talk…"))
        XCTAssertEqual(menu.items.first(where: { $0.title == "Hide Neo Sprite" })?.action.map(NSStringFromSelector),
                       "hideFromSprite")
    }

    func testOneMCPToolExposesDiscoverableCommands() throws {
        let voice = VoiceSessionController(synthesizer: ProbeSynthesizer())
        let controller = NeoSpriteController(voice: voice, onOpenSetup: {}, onListen: {})
        let server = MCPServer(name: "Sprite Test", version: "1", port: 0)
        NeoSpriteTools.register(on: server, controller: controller, voice: voice)
        XCTAssertEqual(server.toolNames, ["sprite"], "No separate service or duplicated tool surface")
        XCTAssertFalse(server.toolNames.contains("voice.reply"))
        let tool = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(server.toolDescriptorsJSON.utf8)) as? [[String: Any]])
        XCTAssertEqual(tool.first?["name"] as? String, "sprite")
    }

    func testParseRejectsUnboundedMotionAndUntrustedInput() throws {
        func parse(_ args: [String: JSONValue]) throws -> NeoSpriteTools.Directive {
            try NeoSpriteTools.Directive(.object(args))
        }
        XCTAssertEqual(try parse(["gesture": .string("wave"), "region": .string("upper-right"), "seconds": .int(12)]).seconds, 12)
        XCTAssertEqual(try parse(["say": .string("Hello")]).say, "Hello")
        for args: [String: JSONValue] in [
            [:], ["gesture": .string("shell")], ["region": .string("outside")],
            ["seconds": .int(100), "gesture": .string("run")],
            ["seconds": .double(Double.infinity), "say": .string("hello")],
            ["say": .string("  ")], ["say": .string(String(repeating:"a", count: 2501))],
            ["say": .string("hey"), "click": .bool(true)]
        ] { XCTAssertThrowsError(try parse(args)) }
    }

    func testActCanNarrateWaveAndTargetWithoutStartingMicrophoneOrClaimingCompletion() async throws {
        let synth = ProbeSynthesizer()
        let voice = VoiceSessionController(synthesizer: synth)
        let controller = NeoSpriteController(voice: voice, onOpenSetup: {}, onListen: {})
        let previousWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })
        controller.setEnabled(true)
        defer { controller.stop() }
        let server = MCPServer(name: "Sprite Test", version: "1", port: 0)
        NeoSpriteTools.register(on: server, controller: controller, voice: voice)
        let help = try await server.invokeRegisteredTool("sprite", arguments: .object(["command": .string("help")]))
        XCTAssertTrue(help.contains("act")); XCTAssertTrue(help.contains("status"))
        let result = try await server.invokeRegisteredTool("sprite", arguments: .object([
            "command": .string("act"),
            "args": .object(["gesture": .string("wave"), "region": .string("upper-right"),
                              "say": .string("我来解释这个功能。"), "seconds": .int(8)])
        ]))
        XCTAssertTrue(result.contains("accepted"), "ACK is not an animation or speech completion claim")
        XCTAssertTrue(result.contains("queued"), "TTS only queues the audio")
        XCTAssertFalse(result.contains("我来解释"), "Speech text must not leak back in action receipts")
        XCTAssertEqual(synth.spoken, ["我来解释这个功能。"])
        XCTAssertTrue(voice.isSpeaking)
        XCTAssertNil(voice.sessionID, "Tool must not enable microphone")
        // Speech must animate the mouth even while a gesture/move is active.
        try await Task.sleep(nanoseconds: 350_000_000)
        let spriteWindow = try XCTUnwrap(NSApp.windows.first(where: {
            $0.identifier?.rawValue == "NeoSpritePanel" && $0.isVisible &&
                !previousWindows.contains(ObjectIdentifier($0))
        }), "Use the window owned by this controller, not a prior test's overlay")
        let robot = try XCTUnwrap(spriteWindow.contentView?.subviews.compactMap({ $0 as? NeoSpriteRenderer }).first)
        let mouth = try XCTUnwrap(robot.scene?.rootNode.childNode(withName: "NeoSpriteMouth", recursively: true))
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertNotNil(mouth.action(forKey: "talk"), "TTS mouth and gesture must animate concurrently")
        }
        let status = try await server.invokeRegisteredTool("sprite", arguments: .object(["command": .string("status")]))
        XCTAssertTrue(status.contains("active"))
        XCTAssertTrue(status.contains("upper-right"))
        let stopped = try await server.invokeRegisteredTool("sprite", arguments: .object([
            "command": .string("stop"), "args": .object(["cancel_audio": .bool(true)])
        ]))
        XCTAssertTrue(stopped.contains("stopped")); XCTAssertEqual(synth.stops, 1)
        let after = try await server.invokeRegisteredTool("sprite", arguments: .object(["command": .string("status")]))
        XCTAssertTrue(after.contains("idle"))
    }

    func testHiddenSpriteCannotBeSilentlyMadeVisibleByAct() async throws {
        let voice = VoiceSessionController(synthesizer: ProbeSynthesizer())
        let controller = NeoSpriteController(voice: voice, onOpenSetup: {}, onListen: {})
        controller.setEnabled(false)
        defer { controller.stop() }
        let server = MCPServer(name: "Sprite Test", version: "1", port: 0)
        NeoSpriteTools.register(on: server, controller: controller, voice: voice)
        do {
            _ = try await server.invokeRegisteredTool("sprite", arguments: .object([
                "command": .string("act"), "args": .object(["gesture": .string("run")])
            ]))
            XCTFail("Hidden Sprite must not be silently enabled")
        } catch {}
        let show = try await server.invokeRegisteredTool("sprite", arguments: .object(["command": .string("show")]))
        XCTAssertTrue(show.contains("true"))
        let hide = try await server.invokeRegisteredTool("sprite", arguments: .object(["command": .string("hide")]))
        XCTAssertTrue(hide.contains("false"))
    }

    func testSpeechDisabledOwnerSettingCannotBeBypassedThroughSprite() async throws {
        let synth = ProbeSynthesizer()
        let voice = VoiceSessionController(synthesizer: synth)
        let controller = NeoSpriteController(voice: voice, onOpenSetup: {}, onListen: {})
        controller.setEnabled(true)
        defer { controller.stop() }
        let server = MCPServer(name: "Sprite Test", version: "1", port: 0)
        NeoSpriteTools.register(on: server, controller: controller, voice: voice, speechAllowed: false)
        do {
            _ = try await server.invokeRegisteredTool("sprite", arguments: .object([
                "command": .string("act"), "args": .object(["say": .string("No speech")])
            ]))
            XCTFail("Disabled voice feature must block Sprite TTS")
        } catch {}
        XCTAssertTrue(synth.spoken.isEmpty)
        // Pure animation is independent of the owner voice setting.
        let gesture = try await server.invokeRegisteredTool("sprite", arguments: .object([
            "command": .string("act"), "args": .object(["gesture": .string("wave")])
        ]))
        XCTAssertTrue(gesture.contains("accepted"))
    }

    func testRemoteSpriteToolRemainsOptIn() {
        let names = NeoYRemoteToolCatalog.availableToolNames(configuration: NeoYControlPlaneConfiguration())
        XCTAssertTrue(names.contains("sprite"), "Setup must list the real native tool")
        let deployment = NeoYDeploymentSettings()
        XCTAssertFalse(deployment.enabledRemoteTools.contains("sprite"), "New installations must not silently grant remote speech")
        XCTAssertFalse(NeoYRemoteToolCatalog.availableToolNames(configuration: NeoYControlPlaneConfiguration()).contains("voice.reply"))
        XCTAssertFalse(NeoYRemoteToolCatalog.normalizeToolNames(["voice.reply", "status"]).contains("voice.reply"))
        XCTAssertEqual(NeoYRemoteToolCatalog.remoteTools(for: ["voice.reply", "sprite"]), ["sprite"])
        XCTAssertEqual(deployment.settingRemoteExposure(
            tools: ["voice.reply", "status", "sprite"], providers: []).enabledRemoteTools,
            ["status", "sprite"], "Retired remote access must not persist")
        let chosen = deployment.settingRemoteExposure(tools: ["sprite", "status"], providers: [])
        XCTAssertTrue(NeoYRemoteToolCatalog.remoteTools(for: chosen.enabledRemoteTools).contains("sprite"))
    }
}
