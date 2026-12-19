import AppKit
import Foundation
import XCTest

@testable import NeoY

final class NativeUISmokeTests: XCTestCase {
    @MainActor
    func testMenuBarOffersOnlyShowSpriteAndGenericQuit() {
        let menu = NeoYAppDelegate().makeStatusMenu()
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        XCTAssertEqual(titles, ["Setup…", "Connect Neo to…", "Get A Sign-In Code", "Show Sprite", "Quit"])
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
    func testPersonalCodeMenuCopiesFreshCodesWithoutOpeningAWindow() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let now = Date()
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        var issued = 0
        var cleanups: [@MainActor @Sendable () -> Void] = []
        func mint() -> NeoPersonalBrowser.LocalCode? {
            issued += 1
            return .init(digits: issued == 1 ? "012345" : "023456", expiresAt: now.addingTimeInterval(120))
        }
        for digits in ["012345","023456"] {
            XCTAssertTrue(NeoPersonalCodeClipboard.copy(mint: mint, to: board, now: { now }) { delay, clear in
                XCTAssertEqual(delay, 120)
                cleanups.append(clear)
            })
            XCTAssertEqual(board.string(forType: .string), digits)
        }
        XCTAssertEqual(issued, 2)
        XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        cleanups[0]()
        XCTAssertEqual(board.string(forType: .string), "023456")
        cleanups[1]()
        XCTAssertNil(board.string(forType: .string))
        XCTAssertEqual(Set(NSApp.windows.map(ObjectIdentifier.init)), before)
        XCTAssertNil(NSApp.modalWindow)
        let delegate = NeoYAppDelegate()
        let menu = delegate.makeStatusMenu()
        let item = try XCTUnwrap(menu.items.first { $0.title == "Get A Sign-In Code" })
        XCTAssertEqual(item.action.map(NSStringFromSelector), "copyPersonalCodeFromMenu")
        XCTAssertTrue(item.target === delegate)
    }

    @MainActor
    func testPersonalCodeCopyLeavesClipboardAloneOnFailureOrLaterUserCopy() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let now = Date()
        board.setString("existing clipboard", forType: .string)
        XCTAssertFalse(NeoPersonalCodeClipboard.copy(mint: { nil }, to: board))
        XCTAssertFalse(NeoPersonalCodeClipboard.copy(mint: {
            .init(digits: "012345", expiresAt: now)
        }, to: board, now: { now }))
        XCTAssertEqual(board.string(forType: .string), "existing clipboard")

        var clear: (@MainActor @Sendable () -> Void)?
        XCTAssertTrue(NeoPersonalCodeClipboard.copy(mint: {
            .init(digits: "012345", expiresAt: now.addingTimeInterval(120))
        }, to: board, now: { now }) { _, action in clear = action })
        board.clearContents()
        board.setString("later user copy", forType: .string)
        clear?()
        XCTAssertEqual(board.string(forType: .string), "later user copy")
    }

}
