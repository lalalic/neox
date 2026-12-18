import XCTest
@testable import NeoY

final class MCPRestRouteTests: XCTestCase {
    func testListAndToolPaths() {
        let listing = MCPServer.restRoute("/mcp/rest/short-lived-token")
        XCTAssertEqual(listing?.token, "short-lived-token")
        XCTAssertNil(listing?.tool)

        let call = MCPServer.restRoute("/mcp/rest/short-lived-token/mcp.chat_gateway")
        XCTAssertEqual(call?.token, "short-lived-token")
        XCTAssertEqual(call?.tool, "mcp.chat_gateway")
    }

    func testURLGetListsAndCallsRegisteredTools() async throws {
        let port = UInt16.random(in: 40000...55000)
        let server = await MainActor.run { () -> MCPServer in
            let server = MCPServer(name: "REST test", port: port)
            server.register(name: "rest.probe", description: "Echo a test response",
                            inputSchema: ["type": "object", "properties": [:]]) { _ in
                "rest-probe-ok"
            }
            server.setPrivilegedAccessToken("test-url-token")
            server.setRemoteAllowedTools(["rest.probe"])
            return server
        }
        try await MainActor.run { try server.start() }
        defer { Task { @MainActor in server.stop() } }
        try await NeoYSleep.sleep(for: .milliseconds(150))

        func request(_ path: String) async throws -> [String: Any] {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)"))
            var request = URLRequest(url: url)
            // Pretend the request arrived through the remote tunnel.
            request.setValue("rest-test", forHTTPHeaderField: "cf-ray")
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let list = try await request("/mcp/rest/test-url-token")
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains { ($0["name"] as? String) == "rest.probe" })

        let call = try await request("/mcp/rest/test-url-token/rest.probe?args=%7B%7D")
        let result = try XCTUnwrap(call["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["text"] as? String, "rest-probe-ok")

        let denied = try await request("/mcp/rest/bad-token/rest.probe")
        XCTAssertNotNil(denied["error"])
    }

    func testTypedContentRemoteOptInPreservesImageWithoutKeepingPayloadOrPath() async throws {
        try await checkTypedContentRoundTrip(core: nil)
    }

    func testTypedContentFromActualRustCoreThroughGateway() async throws {
        let binary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CoreRust/target/debug/neoy-core-rust")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path),
                          "Build CoreRust first to run the complete stdio-to-HTTP test")
        try await checkTypedContentRoundTrip(core: binary)
    }

    private func checkTypedContentRoundTrip(core: URL?) async throws {
        let port = UInt16.random(in: 40000...55000)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-typed-content-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = root.appendingPathComponent("audit.jsonl")
        let audit = ToolCallAudit(url: log)
        // A one-pixel generated PNG; the Rust contract test independently verifies the same image.
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQ6S4HAAHlAR/WLIpyAAAAAElFTkSuQmCC"
        let marker = "fictional-file-not-for-auditing"
        let file = root.appendingPathComponent(marker)
        try XCTUnwrap(Data(base64Encoded: png)).write(to: file)
        let client = core.map {
            NeoYMCPStdioClient(
                executable: $0.path,
                arguments: [],
                environment: ["NEO_CORE_DATA_DIR": root.appendingPathComponent("core").path,
                              "NEO_CORE_FULL_ACCESS_ACK": "I_UNDERSTAND_THIS_GRANTS_FULL_ACCESS"]
            )
        }
        if let client {
            let snapshot = try await client.connect()
            XCTAssertTrue(snapshot.tools.contains { $0.name == "content" })
        }
        defer {
            if let client { Task { await client.stop() } }
        }
        let server = await MainActor.run { () -> MCPServer in
            let server = MCPServer(name: "Typed content fixture", port: port, toolCallAudit: audit)
            server.setPrivilegedAccessToken("fixture-token")
            server.setRemoteAllowedProviders(["core"])
            server.registerFederatedTool(
                descriptor: .object(["name": .string("content"), "description": .string("Fixture typed result"),
                    "inputSchema": .object(["type": .string("object")])]),
                name: "content", provider: "core"
            ) { arguments in
                if let client { return try await client.call(name: "content", arguments: arguments) }
                let forwarded: [String: Any] = [
                    "content": [["type": "image", "mimeType": "image/png", "data": png]],
                    "isError": false,
                ]
                return "mcpresult:" + (try JSONSerialization.data(withJSONObject: forwarded)).base64EncodedString()
            }
            return server
        }
        try await MainActor.run { try server.start() }
        defer { Task { @MainActor in server.stop() } }
        try await NeoYSleep.sleep(for: .milliseconds(150))

        func request(_ path: String? = nil, token: String = "fixture-token") async throws -> [String: Any] {
            var components = URLComponents()
            components.scheme = "http"
            components.host = "127.0.0.1"
            components.port = Int(port)
            components.path = "/mcp/rest/\(token)" + (path.map { "/\($0)" } ?? "")
            if path != nil {
                let arguments = ["path": file.path, "mimeType": "image/png"]
                let data = try JSONSerialization.data(withJSONObject: arguments)
                components.queryItems = [URLQueryItem(name: "args", value: String(decoding: data, as: UTF8.self))]
            }
            var request = URLRequest(url: try XCTUnwrap(components.url))
            request.setValue("typed-content-fixture", forHTTPHeaderField: "cf-ray")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        }
        func toolNames(_ listing: [String: Any]) -> [String] {
            let result = listing["result"] as? [String: Any]
            let tools = result?["tools"] as? [[String: Any]] ?? []
            return tools.compactMap { $0["name"] as? String }
        }

        for grants: Set<String> in [[], ["content"], ["fs"]] {
            await MainActor.run { server.setRemoteAllowedTools(grants) }
            let listing = try await request()
            XCTAssertFalse(toolNames(listing).contains("content"))
            let denied = try await request("content")
            XCTAssertNotNil(denied["error"])
        }
        await MainActor.run { server.setRemoteAllowedTools(["content", "fs"]) }
        let listing = try await request()
        XCTAssertTrue(toolNames(listing).contains("content"))
        let unauthenticated = try await request("content", token: "wrong-fixture-token")
        XCTAssertNotNil(unauthenticated["error"])
        let call = try await request("content")
        let result = try XCTUnwrap(call["result"] as? [String: Any])
        let blocks = try XCTUnwrap(result["content"] as? [[String: String]])
        XCTAssertEqual(blocks, [["type": "image", "mimeType": "image/png", "data": png]])
        XCTAssertNil(result["structuredContent"])

        audit.flush()
        let serialized = try String(contentsOf: log, encoding: .utf8)
        XCTAssertFalse(serialized.contains(marker))
        XCTAssertFalse(serialized.contains(png))
        let entries = try serialized.split(separator: "\n").map { line in
            try JSONDecoder().decode(ToolCallAudit.Entry.self, from: Data(line.utf8))
        }
        XCTAssertEqual(entries.filter { $0.tool == "content" }.suffix(2).map(\.status), [.started, .succeeded])
        XCTAssertTrue(entries.filter { $0.tool == "content" }.allSatisfy { $0.input == nil && $0.output == nil })
    }

    func testEncodedComponentsAndInvalidPaths() {
        XCTAssertEqual(MCPServer.restRoute("/mcp/rest/a%2Bb/shell")?.token, "a+b")
        for path in ["/mcp/rest/", "/mcp/rest/t/", "/mcp/rest/t/shell/extra",
                     "/mcp/rest", "/mcp/rest//shell"] {
            XCTAssertNil(MCPServer.restRoute(path), path)
        }
    }
}
