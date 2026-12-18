import AppKit
import Foundation
import XCTest

@testable import NeoY

final class NativeUISmokeTests: XCTestCase {
    @MainActor
    func testMenuBarOffersOnlyShowSpriteAndGenericQuit() {
        let menu = NeoYAppDelegate().makeStatusMenu()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Setup…", "Connect Neo to…", "Get Personal Sign-In Code…", "Show Sprite", "Quit"])
        let show = menu.items.first { $0.title == "Show Sprite" }
        XCTAssertEqual(show?.action.map(NSStringFromSelector), "showSpriteFromMenu")
        XCTAssertEqual(show?.state, .off, "Show is an action, not a hide toggle")
        XCTAssertFalse(titles.contains("Listen & Talk…"))
        XCTAssertFalse(titles.contains("Autonomous Roaming"))
        XCTAssertFalse(titles.contains("Reset Sprite Position"))
        XCTAssertFalse(titles.contains("Quit Neo"))
    }

    func testMenuVisibilityRespectsVoiceFeatureSwitch() {
        var capabilities = NeoYCapabilityConfiguration()
        XCTAssertTrue(NeoYMenuVisibility(capabilities: capabilities).showsVoice)

        capabilities.set(.captureTour, enabled: false)
        XCTAssertTrue(NeoYMenuVisibility(capabilities: capabilities).showsVoice)

        capabilities.disabledTools.insert("voice.reply")
        XCTAssertTrue(NeoYMenuVisibility(capabilities: capabilities).showsVoice,
                      "Retired MCP tool settings must not disable local Sprite speech")
        capabilities.disabledTools.remove("voice.reply")
        XCTAssertTrue(NeoYMenuVisibility(capabilities: capabilities).showsVoice)
        capabilities.disabledTools.insert("voice.session")
        XCTAssertFalse(NeoYMenuVisibility(capabilities: capabilities).showsVoice)

        capabilities.set(.captureTour, enabled: true)
        XCTAssertFalse(NeoYMenuVisibility(capabilities: capabilities).showsVoice)
    }

    @MainActor
    func testNativeSmokeDescriptorResourceAndResultShareOneURI() async throws {
        let server = MCPServer(name: "test", port: 0)
        NativeUISmoke.register(on: server)
        XCTAssertEqual(NativeUISmoke.resourceURI, "ui://widget/neoy-smoke-v3.html")

        let descriptorData = Data(server.toolDescriptorsJSON.utf8)
        let descriptors = try XCTUnwrap(try JSONSerialization.jsonObject(with: descriptorData) as? [[String: Any]])
        let tool = try XCTUnwrap(descriptors.first { $0["name"] as? String == NativeUISmoke.toolName })
        let meta = try XCTUnwrap(tool["_meta"] as? [String: Any])
        let ui = try XCTUnwrap(meta["ui"] as? [String: Any])
        XCTAssertEqual(ui["resourceUri"] as? String, NativeUISmoke.resourceURI)
        XCTAssertEqual(meta["ui/resourceUri"] as? String, NativeUISmoke.resourceURI)
        XCTAssertEqual(meta["openai/outputTemplate"] as? String, NativeUISmoke.resourceURI)
        XCTAssertEqual(Set(server.resourceURIs), Set([NativeUISmoke.resourceURI, NativeUISmoke.legacyResourceURI]))

        let result = try await server.invokeRegisteredTool(NativeUISmoke.toolName, arguments: .object([:]))
        let resultObject = try decodeResult(result)
        let structured = try XCTUnwrap(resultObject["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["resourceUri"] as? String, NativeUISmoke.resourceURI)
        let resultMeta = try XCTUnwrap(resultObject["_meta"] as? [String: Any])
        XCTAssertEqual((resultMeta["ui"] as? [String: Any])?["resourceUri"] as? String, NativeUISmoke.resourceURI)
    }

    func testServerAdvertisesMCPAppsExtension() throws {
        guard case .object(let capabilities) = MCPServer.advertisedCapabilities,
              case .object(let extensions)? = capabilities["extensions"],
              case .object(let ui)? = extensions[MCPServer.mcpAppExtensionID],
              case .array(let mimeTypes)? = ui["mimeTypes"] else {
            return XCTFail("MCP Apps extension capability missing")
        }
        XCTAssertEqual(mimeTypes, [.string(NativeUISmoke.mimeType)])
    }

    func testNativeSmokeHTMLPerformsMCPAppsViewHandshake() {
        XCTAssertTrue(NativeUISmoke.html.contains("ui/initialize"))
        XCTAssertTrue(NativeUISmoke.html.contains("ui/notifications/initialized"))
        XCTAssertTrue(NativeUISmoke.html.contains("appInfo"))
        XCTAssertTrue(NativeUISmoke.html.contains("appCapabilities"))
    }

    func testNativeSmokeResourcesReturnPrivateNoCacheHints() throws {
        for uri in [NativeUISmoke.resourceURI, NativeUISmoke.legacyResourceURI] {
            let result = try NativeUISmoke.resourceResult(uri: uri)
            let object = try decodeResult(result)
            XCTAssertEqual(object["ttlMs"] as? Int, 0)
            XCTAssertEqual(object["cacheScope"] as? String, "private")
        }
    }

    func testNativeSmokeResourceCanBeExplicitlyAllowedRemotelyWithoutOpeningWidgetProvider() {
        XCTAssertTrue(MCPServer.remoteResourceAllowed(
            uri: NativeUISmoke.resourceURI,
            explicitURIs: [NativeUISmoke.resourceURI, NativeUISmoke.legacyResourceURI],
            providers: []
        ))
        XCTAssertTrue(MCPServer.remoteResourceAllowed(
            uri: NativeUISmoke.legacyResourceURI,
            explicitURIs: [NativeUISmoke.resourceURI, NativeUISmoke.legacyResourceURI],
            providers: []
        ))
        XCTAssertFalse(MCPServer.remoteResourceAllowed(
            uri: "ui://widget/other.html",
            explicitURIs: [NativeUISmoke.resourceURI, NativeUISmoke.legacyResourceURI],
            providers: []
        ))
    }

    func testRemoteToolNormalizationAddsChatGPTMetadataAndRepairsNumericBooleans() throws {
        let normalized = MCPServer.normalizeRemoteTool([
            "name": "shell.exec",
            "inputSchema": [
                "type": "object",
                "properties": ["items": ["type": "array", "minItems": true]],
            ],
        ])

        XCTAssertEqual(normalized["title"] as? String, "Shell Exec")
        let schemes = try XCTUnwrap(normalized["securitySchemes"] as? [[String: Any]])
        XCTAssertEqual(schemes.first?["type"] as? String, "oauth2")
        let metadata = try XCTUnwrap(normalized["_meta"] as? [String: Any])
        XCTAssertNotNil(metadata["securitySchemes"])
        let annotations = try XCTUnwrap(normalized["annotations"] as? [String: Any])
        XCTAssertEqual(annotations["readOnlyHint"] as? Bool, false)
        let schema = try XCTUnwrap(normalized["inputSchema"] as? [String: Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        let items = try XCTUnwrap(properties["items"] as? [String: Any])
        XCTAssertEqual(items["minItems"] as? Int, 1)
    }

    private func decodeResult(_ encoded: String) throws -> [String: Any] {
        let prefix = "mcpresult:"
        XCTAssertTrue(encoded.hasPrefix(prefix))
        let data = try XCTUnwrap(Data(base64Encoded: String(encoded.dropFirst(prefix.count))))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    @MainActor
    func testPersonalCodeMenuIssuesImmediatelyWithoutModalSession() throws {
        let ui = NeoPersonalCodePanel()
        var issued = 0
        func mint() -> NeoPersonalBrowser.LocalCode? {
            issued += 1
            return .init(digits: "012345", expiresAt: Date().addingTimeInterval(120))
        }
        ui.request(mint: mint)
        XCTAssertEqual(issued, 1)
        ui.request(mint: mint)
        XCTAssertEqual(issued, 1, "Reopening the visible window must not replace its code")
        let panel = try XCTUnwrap(NSApp.windows.first { $0.title == "Neo Personal sign-in" } as? NSPanel)
        defer { panel.close() }
        XCTAssertTrue(panel.styleMask.contains(.closable))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertNil(NSApp.modalWindow)
        let menu = NeoYAppDelegate().makeStatusMenu()
        menu.update()
        XCTAssertTrue(menu.items.contains { $0.title == "Get Personal Sign-In Code…" && $0.isEnabled })
    }

}
