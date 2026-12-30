import Foundation
import CryptoKit
import Network
import Combine

/// MCP (Model Context Protocol) server using Streamable HTTP transport.
///
/// Runs a lightweight HTTP server via Network.framework that speaks
/// JSON-RPC 2.0 over POST — compatible with VS Code, Claude Desktop,
/// and any MCP client.
///
/// ```swift
/// let server = MCPServer(name: "my-app", port: 9223)
/// server.register(tools: myToolProvider.tools)
/// try server.start()
/// ```
///
/// VS Code `.vscode/mcp.json`:
/// ```json
/// { "servers": { "my-app": { "url": "http://localhost:9223/mcp" } } }
/// ```
public struct HTTPRouteResponse: Sendable {
    public let status: Int
    public let body: Data?
    public let contentType: String?

    public init(status: Int, body: Data? = nil, contentType: String? = nil) {
        self.status = status
        self.body = body
        self.contentType = contentType
    }
}

public typealias HTTPRouteHandler = @Sendable (
    String, [String: String], [String: String], Data?
) async -> HTTPRouteResponse

public typealias MCPResourceHandler = @Sendable (String) async throws -> String

@MainActor
public final class MCPServer {

    nonisolated static let mcpAppExtensionID = "io.modelcontextprotocol/ui"
    nonisolated static let mcpAppMimeType = "text/html;profile=mcp-app"
    nonisolated static let modernProtocolVersion = "2026-07-28"
    nonisolated static let supportedProtocolVersions = [modernProtocolVersion, "2025-11-25", "2025-06-18", "2025-03-26"]

    nonisolated static var advertisedCapabilities: JSONValue {
        .object([
            "tools": .object(["listChanged": .bool(false)]),
            "resources": .object([
                "listChanged": .bool(false),
                "subscribe": .bool(false),
            ]),
            "extensions": .object([
                mcpAppExtensionID: .object([
                    "mimeTypes": .array([.string(mcpAppMimeType)]),
                ]),
            ]),
        ])
    }

    /// Server identity shown to MCP clients.
    public let name: String

    /// Server version shown to MCP clients.
    public let version: String

    /// TCP port the server listens on.
    public let port: UInt16

    /// Optional Bonjour service name; when set the listener advertises `_mcp._tcp`.
    public let bonjourName: String?

    nonisolated private let gatewayBrowserSessions = UnifiedGatewayBrowserSessions()
    nonisolated private let personalBrowser: NeoPersonalBrowser
    nonisolated private let personalAdapterPort: UInt16
    private let fixtureLoopback: Bool
    nonisolated private let fixtureFileMounts: [String:URL]?
    private let fixtureRustFile: (binary:URL,mounts:URL)?
    private let studioLiveRoot: URL
    nonisolated private let studioGNMRoot: URL
    nonisolated private let studioReleaseRoot: URL
    nonisolated private let spriteAppearance: NeoSpriteAppearanceStore?

    private var listener: NWListener?
    private var toolHandlers: [String: ToolHandler] = [:]
    private var federatedToolProviders: [String: String] = [:]
    private var mcpTools: [[String: Any]] = []
    private var protectedToolNames: Set<String> = []
    private var mcpResources: [[String: Any]] = []
    private var resourceHandlers: [String: MCPResourceHandler] = [:]
    private var privilegedAccessToken: String?
    private var oauthService: NeoYOAuthService?
    private var remoteAllowedTools: Set<String> = []
    private var disabledFeatureTools: Set<String> = []
    private var remoteAllowedProviders: Set<String> = []
    private var remoteAllowedResourceURIs: Set<String> = []
    private var httpRoutes: [String: HTTPRouteHandler] = [:]
    // Dedicated queue for all network I/O — avoids blocking on MainActor
    private let httpQueue = DispatchQueue(label: "mcp-server-http", qos: .userInitiated)
    // Snapshot of state for nonisolated access from httpQueue
    // Written on MainActor during register/start, read on httpQueue — safe by construction
    nonisolated(unsafe) private var _snapshotName: String = ""
    nonisolated(unsafe) private var _snapshotVersion: String = ""
    nonisolated(unsafe) private var _snapshotTools: [[String: Any]] = []
    nonisolated(unsafe) private var _snapshotHandlers: [String: ToolHandler] = [:]
    nonisolated(unsafe) private var _snapshotFederatedToolProviders: [String: String] = [:]
    nonisolated(unsafe) private var _snapshotToolNames: [String] = []
    nonisolated(unsafe) private var _snapshotProtectedToolNames: Set<String> = []
    nonisolated(unsafe) private var _snapshotResources: [[String: Any]] = []
    nonisolated(unsafe) private var _snapshotResourceHandlers: [String: MCPResourceHandler] = [:]
    nonisolated(unsafe) private var _snapshotPrivilegedAccessToken: String?
    nonisolated(unsafe) private var _snapshotOAuthService: NeoYOAuthService?
    nonisolated(unsafe) private var _snapshotRemoteAllowedTools: Set<String> = []
    nonisolated(unsafe) private var _snapshotDisabledFeatureTools: Set<String> = []
    nonisolated(unsafe) private var _snapshotRemoteAllowedProviders: Set<String> = []
    nonisolated(unsafe) private var _snapshotRemoteAllowedResourceURIs: Set<String> = []
    nonisolated(unsafe) private var _snapshotHTTPRoutes: [String: HTTPRouteHandler] = [:]

    /// Whether the server is currently listening.
    @Published public private(set) var isRunning = false

    /// Log callback for debugging.
    public var onLog: ((String) -> Void)?

    /// Called for every HTTP request line (e.g. "POST /mcp") — safe to call from the network queue.
    public nonisolated(unsafe) var onRequest: ((String) -> Void)?

    /// Called on every tools/call with the tool name and compact JSON of its arguments.
    public nonisolated(unsafe) var onToolCall: ((UUID, String, String) -> Void)?

    /// Called after a tool handler has returned or failed.
    public nonisolated(unsafe) var onToolCallFinished: ((UUID) -> Void)?

    func mintPersonalCodeFromLocalMenu() -> NeoPersonalBrowser.LocalCode? {
        guard isRunning else { return nil }
        return personalBrowser.mintLocalCode()
    }

    public convenience init(name: String = "mcp-server", version: String = "1.0.0", port: UInt16 = 9223,
                            bonjourName: String? = nil, toolCallAudit: ToolCallAudit = ToolCallAudit()) {
        self.init(name: name, version: version, port: port, bonjourName: bonjourName, toolCallAudit: toolCallAudit,
                  personalBrowser: NeoPersonalBrowser(root: NeoYPaths.supportDirectory.appendingPathComponent("personal-browser"),
                    otp: NeoYPaths.supportDirectory.appendingPathComponent("dots-remote-private")),
                  personalAdapterPort: 8990, fixtureLoopback: false)
    }

    init(name: String, version: String, port: UInt16, bonjourName: String? = nil,
         toolCallAudit: ToolCallAudit = ToolCallAudit(), personalBrowser: NeoPersonalBrowser,
         personalAdapterPort: UInt16, fixtureLoopback: Bool,
         fixtureFileMounts:[String:URL]?=nil, fixtureRustFile:(URL,URL)?=nil,
         fixtureStudioGNMRoot: URL? = nil, fixtureStudioReleaseRoot: URL? = nil,
         fixtureSpriteAppearance: NeoSpriteAppearanceStore? = nil,
         fixtureStudioLiveRoot: URL? = nil) {
        self.name = name
        self.version = version
        self.port = port
        self.bonjourName = bonjourName
        self.toolCallAudit = toolCallAudit
        self.personalBrowser = personalBrowser
        self.personalAdapterPort = personalAdapterPort
        self.fixtureLoopback = fixtureLoopback
        self.fixtureFileMounts=fixtureFileMounts
        self.fixtureRustFile=fixtureRustFile
        let gnmRoot = NeoYPaths.supportDirectory.appendingPathComponent("sprite-studio-gnm", isDirectory: true)
        studioGNMRoot = fixtureLoopback ? fixtureStudioGNMRoot ?? gnmRoot : gnmRoot
        studioReleaseRoot = fixtureLoopback ? fixtureStudioReleaseRoot ?? NeoSpriteStudioRelease.root : NeoSpriteStudioRelease.root
        studioLiveRoot = (fixtureLoopback ? fixtureStudioLiveRoot : nil) ?? NeoSpriteStudioLive.root
        spriteAppearance = fixtureLoopback ? fixtureSpriteAppearance : NeoSpriteAppearanceStore.shared
    }

    public nonisolated(unsafe) let toolCallAudit: ToolCallAudit

    deinit {
        listener?.cancel()
    }

    // MARK: - Tool Registration

    /// Register tools from CopilotSDK `ToolDefinition` array.
    public func register(tools: [ToolDefinition], protected: Bool = false) {
        for tool in tools {
            toolHandlers[tool.name] = tool.handler
            mcpTools.append(buildMCPSchema(tool))
            if protected { protectedToolNames.insert(tool.name) }
        }
        refreshSnapshots()
    }

    /// Register a single tool by name, description, schema, and handler.
    public func register(name: String, description: String,
                         inputSchema: [String: Any] = ["type": "object", "properties": [String: Any]()],
                         protected: Bool = false,
                         handler: @escaping ToolHandler) {
        toolHandlers[name] = handler
        mcpTools.append([
            "name": name,
            "description": description,
            "inputSchema": inputSchema
        ])
        if protected { protectedToolNames.insert(name) }
        refreshSnapshots()
    }

    /// Register a federated MCP tool while preserving its full descriptor metadata.
    public func registerFederatedTool(descriptor: JSONValue, name: String, protected: Bool = true,
                                      provider: String? = nil, handler: @escaping ToolHandler) {
        guard case .object(var object) = descriptor else { return }
        object["name"] = .string(name)
        toolHandlers[name] = handler
        federatedToolProviders[name] = provider
        mcpTools.removeAll { ($0["name"] as? String) == name }
        mcpTools.append(object.mapValues(Self.jsonValueToAny))
        if protected { protectedToolNames.insert(name) }
        refreshSnapshots()
    }

    /// Register one MCP resource descriptor and its resources/read handler.
    public func registerFederatedResource(descriptor: JSONValue, uri: String, handler: @escaping MCPResourceHandler) {
        guard case .object(var object) = descriptor else { return }
        object["uri"] = .string(uri)
        resourceHandlers[uri] = handler
        mcpResources.removeAll { ($0["uri"] as? String) == uri }
        mcpResources.append(object.mapValues(Self.jsonValueToAny))
        refreshSnapshots()
    }

    public func unregisterResource(uri: String) {
        resourceHandlers.removeValue(forKey: uri)
        mcpResources.removeAll { ($0["uri"] as? String) == uri }
        refreshSnapshots()
    }

    /// Register an HTTP route on this server. Routes share the same listener/port as MCP.
    public func registerHTTPRoute(method: String, path: String, handler: @escaping HTTPRouteHandler) {
        httpRoutes["\(method.uppercased()) \(path)"] = handler
        refreshSnapshots()
    }

    /// Remove an HTTP route.
    public func unregisterHTTPRoute(method: String, path: String) {
        httpRoutes.removeValue(forKey: "\(method.uppercased()) \(path)")
        refreshSnapshots()
    }

    /// Unregister a tool by name.
    public func unregister(name: String) {
        toolHandlers.removeValue(forKey: name)
        federatedToolProviders.removeValue(forKey: name)
        mcpTools.removeAll { ($0["name"] as? String) == name }
        protectedToolNames.remove(name)
        refreshSnapshots()
    }

    public func setPrivilegedAccessToken(_ token: String?) {
        privilegedAccessToken = token
        refreshSnapshots()
    }

    public func configureOAuth(clientID: String, consentToken: String, stateURL: URL,
                               gatewayStateURL: URL? = nil,
                               mobilePairingApproval: (@MainActor @Sendable (String, String, String, @escaping @Sendable (Bool) -> Void) -> Void)? = nil,
                               externalPairingApproval: (@MainActor @Sendable (String, String, String, @escaping @Sendable (Bool) -> Void) -> Void)? = nil) {
        oauthService = NeoYOAuthService(clientID: clientID, consentToken: consentToken,
                                        stateURL: stateURL, gatewayStateURL: gatewayStateURL,
                                        mobilePairingApproval: mobilePairingApproval, externalPairingApproval: externalPairingApproval)
        gatewayBrowserSessions.configure(file:stateURL.deletingLastPathComponent()
            .appendingPathComponent("dashboard-sessions.json"),operatorCredential:consentToken)
        refreshSnapshots()
    }

    func setDisabledFeatureTools(_ tools: Set<String>) {
        disabledFeatureTools = tools.subtracting(NeoYCoreRuntime.toolNames)
        refreshSnapshots()
    }

    func setRemoteAllowedTools(_ tools: Set<String>) {
        remoteAllowedTools = tools
        refreshSnapshots()
    }

    func setRemoteAllowedProviders(_ providers: Set<String>) {
        remoteAllowedProviders = providers
        refreshSnapshots()
    }

    func setRemoteAllowedResourceURIs(_ uris: Set<String>) {
        remoteAllowedResourceURIs = uris
        refreshSnapshots()
    }

    private func refreshSnapshots() {
        _snapshotName = name
        _snapshotVersion = version
        _snapshotTools = mcpTools
        _snapshotHandlers = toolHandlers
        _snapshotFederatedToolProviders = federatedToolProviders
        _snapshotToolNames = toolNames
        _snapshotProtectedToolNames = protectedToolNames
        _snapshotResources = mcpResources
        _snapshotResourceHandlers = resourceHandlers
        _snapshotPrivilegedAccessToken = privilegedAccessToken
        _snapshotOAuthService = oauthService
        _snapshotRemoteAllowedTools = remoteAllowedTools
        _snapshotDisabledFeatureTools = disabledFeatureTools
        _snapshotRemoteAllowedProviders = remoteAllowedProviders
        _snapshotRemoteAllowedResourceURIs = remoteAllowedResourceURIs
        _snapshotHTTPRoutes = httpRoutes
    }

    /// All registered tool names.
    public var toolNames: [String] {
        Array(toolHandlers.keys).sorted()
    }

    /// Tool descriptors for in-process federation tests and diagnostics.
    /// External MCP clients use tools/list instead.
    var toolDescriptorsJSON: String {
        guard JSONSerialization.isValidJSONObject(mcpTools),
              let data = try? JSONSerialization.data(withJSONObject: mcpTools),
              let value = String(data: data, encoding: .utf8) else { return "[]" }
        return value
    }

    @MainActor
    func invokeRegisteredTool(_ name: String, arguments: JSONValue) async throws -> String {
        guard let handler = toolHandlers[name] else {
            throw NeoYRuntimeControlError.federation("Unknown registered tool '\(name)'")
        }
        return try await handler(arguments)
    }

    public var resourceURIs: [String] {
        Array(resourceHandlers.keys).sorted()
    }

    /// Optional root directory for serving static files at `/assets/`.
    nonisolated(unsafe) private var _staticFileRoot: URL?
    nonisolated(unsafe) private var _rustFileSidecar: NeoYRustFileSidecar?

    /// Set a root directory to serve static files from via GET `/assets/...`.
    public func setStaticFileRoot(_ url: URL?) {
        _staticFileRoot = url
    }

    // MARK: - Server Lifecycle

    /// Start listening for MCP connections.
    public func start() throws {
        // Snapshot MainActor-isolated state for use on httpQueue
        _snapshotName = name
        _snapshotVersion = version
        _snapshotTools = mcpTools
        _snapshotHandlers = toolHandlers
        _snapshotFederatedToolProviders = federatedToolProviders
        _snapshotToolNames = toolNames
        _snapshotProtectedToolNames = protectedToolNames
        _snapshotResources = mcpResources
        _snapshotResourceHandlers = resourceHandlers
        _snapshotPrivilegedAccessToken = privilegedAccessToken
        _snapshotOAuthService = oauthService
        _snapshotRemoteAllowedTools = remoteAllowedTools
        _snapshotDisabledFeatureTools = disabledFeatureTools
        _snapshotRemoteAllowedProviders = remoteAllowedProviders
        _snapshotRemoteAllowedResourceURIs = remoteAllowedResourceURIs
        _snapshotHTTPRoutes = httpRoutes

        // Optional, least-privileged file serving process. Swift remains the
        // single externally reachable gateway; missing sidecar is safe fallback.
        if !fixtureLoopback || fixtureRustFile != nil {
            _rustFileSidecar = NeoYRustFileSidecar(staticRoot: _staticFileRoot,fixture:fixtureRustFile)
        }

        let parameters = NWParameters.tcp
        if fixtureLoopback { parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:NWEndpoint.Port(integerLiteral:port)) }
        let listener: NWListener
        do {
            listener = try fixtureLoopback ? NWListener(using: parameters) : NWListener(using: parameters, on: NWEndpoint.Port(integerLiteral: port))
        } catch {
            _rustFileSidecar?.stop()
            _rustFileSidecar = nil
            throw error
        }

        if let bonjourName {
            listener.service = NWListener.Service(name: bonjourName, type: "_mcp._tcp")
        }

        listener.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isRunning = true
                    
                case .failed(let error):
                    self.isRunning = false
                    self.log("MCP Server failed: \(error)")
                case .cancelled:
                    self.isRunning = false
                    self.log("MCP Server stopped")
                default:
                    break
                }
            }
        }

        let queue = httpQueue
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.setupConnection(connection, queue: queue)
        }

        listener.start(queue: httpQueue)
        self.listener = listener
    }

    /// Stop the server.
    public func stop() {
        _rustFileSidecar?.stop()
        _rustFileSidecar = nil
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    nonisolated static func remoteProvider(forToolName name: String,
                                           ownership: [String: String]) -> String? {
        if let owner = ownership[name] { return owner }
        if name.hasPrefix("mcp.") {
            let parts = name.split(separator: ".", maxSplits: 2).map(String.init)
            return parts.count >= 2 ? parts[1] : nil
        }
        if name.hasPrefix("events.") { return "events" }
        return nil
    }

    nonisolated static func remoteToolAllowed(_ name: String, tools: Set<String>,
                                              providers: Set<String>, ownership: [String: String]) -> Bool {
        if name == "content" {
            // A new representation is not permission to read files or a provider-wide grant.
            return tools.contains("content") && tools.contains("fs")
        }
        return tools.contains(name)
            || remoteProvider(forToolName: name, ownership: ownership).map { providers.contains($0) } == true
    }

    nonisolated private static func remoteProvider(forResourceURI uri: String) -> String? {
        for prefix in ["ui://", "mcp-federation://"] where uri.hasPrefix(prefix) {
            let rest = uri.dropFirst(prefix.count)
            return rest.split(separator: "/", maxSplits: 1).first.map(String.init)
        }
        return nil
    }

    nonisolated static func remoteResourceAllowed(uri: String,
                                                  explicitURIs: Set<String>,
                                                  providers: Set<String>) -> Bool {
        if explicitURIs.contains(uri) { return true }
        return remoteProvider(forResourceURI: uri).map { providers.contains($0) } ?? false
    }

    // MARK: - HTTP Connection Handling (runs on httpQueue, NOT MainActor)

    /// Set up a new connection — called from httpQueue via newConnectionHandler.
    nonisolated private func setupConnection(_ connection: NWConnection, queue: DispatchQueue) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                self.receiveHTTPData(connection: connection, accumulated: Data())
            case .failed, .cancelled:
                UnifiedGatewayInFlight.shared.cancel(for: connection)
                connection.cancel()
            default:
                break
            }
        }
        // Auto-cancel after 900s to prevent CLOSE_WAIT buildup.
        // Generous so a large file transfer over slow WiFi isn't cut mid-stream.
        // Every response path cancels its connection after sending, so this only
        // sweeps connections that never complete a request.
        queue.asyncAfter(deadline: .now() + 900) { [weak connection] in
            if let connection, !VNCWebSocketProxy.shared.isActive(connection) {
                connection.cancel()
            }
        }
        connection.start(queue: queue)
    }

    /// Accumulate TCP data until full HTTP request is received, then process it.
    nonisolated private func receiveHTTPData(connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak self] content, _, isComplete, error in
            guard let self else { return }

            if error != nil {
                connection.cancel()
                return
            }

            var data = accumulated
            if let content, !content.isEmpty {
                data.append(content)
            }

            // Parse HTTP headers as bytes. Multipart attachment bodies are binary;
            // decoding the entire request as UTF-8 corrupts or rejects them.
            if data.count > 48 * 1024 * 1024 + 65_536 { connection.cancel(); return }
            if let terminator=data.range(of: Data("\r\n\r\n".utf8)) {
                let headerData=data.subdata(in:0..<terminator.lowerBound)
                guard let header=String(data:headerData,encoding:.utf8),headerData.count<=65_536 else {
                    connection.cancel();return
                }
                let headerLines=header.split(separator:"\r\n")
                let lengths=headerLines.filter { $0.lowercased().hasPrefix("content-length:") }
                let transferEncoding=headerLines.contains { $0.lowercased().hasPrefix("transfer-encoding:") }
                guard lengths.count<=1 && !transferEncoding else {connection.cancel();return}
                let value=lengths.first?.split(separator:":",maxSplits:1).last?.trimmingCharacters(in:.whitespaces)
                let expected=Int(value ?? "0") ?? -1
                guard expected>=0 && expected<=48*1024*1024 else {connection.cancel();return}
                if let target = headerLines.first?.split(separator: " ").dropFirst().first,
                   let path = target.split(separator: "?", maxSplits: 1).first {
                    let detail = String(path)
                    let bound = NeoMiniAppHost.maxBytes(detail) ?? NeoStyleWorkshop.maxBytes(detail) ?? (NeoSpriteStudioAppearance.action(detail) != nil ? NeoSpriteStudioAppearance.maxBytes : nil)
                        ?? (NeoSpriteStudioGNM.action(detail) != nil ? NeoSpriteStudioGNM.maxBytes : nil)
                        ?? NeoSpriteStudioConcepts.action(detail)?.maxBytes ??
                        (NeoSpriteStudioWeb.processesStill(detail) ? NeoSpriteStill.maxBytes : nil)
                    if let bound, expected > bound {
                        self.sendHTTP(connection: connection, status: 413, body: nil,
                                      extraHeaders: ["Cache-Control": "no-store"])
                        return
                    }
                }
                let bodyOffset=terminator.upperBound
                if data.count-bodyOffset>=expected {
                    let raw=header+"\r\n\r\n"
                    self.processHTTPRequest(raw:raw, connection:connection,
                        binaryBody:expected>0 ? data.subdata(in:bodyOffset..<(bodyOffset+expected)) : nil)
                    return
                }
            }
            if isComplete || (content == nil && accumulated.isEmpty) {
                connection.cancel();return
            }
            self.receiveHTTPData(connection:connection, accumulated:data)
        }
    }

    // MARK: - HTTP Request Router (nonisolated — runs on httpQueue)

    nonisolated private func processHTTPRequest(raw: String, connection: NWConnection, binaryBody: Data? = nil) {
        let lines = raw.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else {
            sendHTTP(connection: connection, status: 400, body: nil)
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendHTTP(connection: connection, status: 400, body: nil)
            return
        }

        let method = String(parts[0])
        let requestTarget = String(parts[1])
        let path = String(requestTarget.split(separator: "?", maxSplits: 1).first ?? "")
        let restRoute = Self.restRoute(path)

        var rangeHeader: String?
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[key] = value
            if key == "range" { rangeHeader = value }
        }
        let queryToken = URLComponents(string: "http://localhost\(requestTarget)")?
            .queryItems?.first(where: { $0.name == "token" })?.value
        let bearerToken: String? = {
            guard let value = headers["authorization"] else { return nil }
            let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else { return nil }
            return parts[1]
        }()
        // A WebSocket cannot set a Bearer header from JavaScript. Accept the
        // existing Neo credential as a base64url subprotocol offer, but never
        // echo that offer in the upgrade response.
        let wsToken: String? = headers["sec-websocket-protocol"]?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { $0.hasPrefix("neo-auth.") })
            .flatMap { offered in
                let value = String(offered.dropFirst("neo-auth.".count))
                    .replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                let padded = value.padding(toLength: ((value.count + 3) / 4) * 4, withPad: "=", startingAt: 0)
                return Data(base64Encoded: padded).flatMap { String(data: $0, encoding: .utf8) }
            }
        let presentedToken = restRoute?.token ?? bearerToken ?? queryToken ?? wsToken
        let isCloudflareProxy = headers["cf-connecting-ip"] != nil || headers["cf-ray"] != nil
        let loopbackConnection = Self.isLoopback(connection.endpoint)
        let isDirectLoopback = loopbackConnection && !isCloudflareProxy
        // Internal transport fact for narrowly scoped OAuth pairing guards;
        // overwrite any client-supplied value after parsing request headers.
        headers["x-neo-direct-loopback"] = isDirectLoopback ? "true" : "false"
        headers["x-neo-connection-loopback"] = loopbackConnection ? "true" : "false"
        let isPrivileged = isDirectLoopback ||
            (_snapshotPrivilegedAccessToken != nil && presentedToken == _snapshotPrivilegedAccessToken) ||
            (_snapshotOAuthService?.isAuthorizedBearer(presentedToken) == true)

        // Never expose credentials embedded in REST URLs to request logs.
        if let onRequest {
            onRequest("\(method) \(path.hasPrefix("/mcp/rest/") ? "/mcp/rest/<redacted>" : path)")
        }

        // Keep original bytes for all request bodies, including attachments.
        let body=binaryBody

        // First-party Neo Setup input issuer. Local operator authorization
        // is mandatory even on loopback; browser OAuth clients cannot call it.
        // Issued values authorize only one provider callback and expire in 120s.
        if path == "/setup/security-input/v1/issue" {
            let authorized = isDirectLoopback && method == "POST"
                && bearerToken != nil && _snapshotPrivilegedAccessToken != nil
                && bearerToken == _snapshotPrivilegedAccessToken
                && headers["content-type"]?.lowercased().hasPrefix("application/json") == true
                && (body?.count ?? 0) <= 1024
            guard authorized else {
                sendHTTP(connection: connection, status: 403, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
            let object = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            guard let provider = object?["provider"] as? String,
                  let issued = _snapshotOAuthService?.issueSetupAuthorization(
                    provider: provider, redirectURI: object?["redirect_uri"] as? String) else {
                sendHTTP(connection: connection, status: 400, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
            let payload: [String: Any] = [
                "secret": issued.secret,
                "provider": provider,
                "expires_at": ISO8601DateFormatter().string(from: issued.expiresAt)
            ]
            let encoded = try? JSONSerialization.data(withJSONObject: payload)
            sendHTTP(connection: connection, status: 200, body: encoded,
                     contentType: "application/json",
                     extraHeaders: ["Cache-Control": "no-store", "Pragma": "no-cache"])
            return
        }

        if let oauth = _snapshotOAuthService,
           let response = oauth.handle(method: method, path: path, requestTarget: requestTarget, headers: headers, body: body) {
            sendHTTP(connection: connection, status: response.status, body: response.body,
                     contentType: response.contentType, extraHeaders: response.headers)
            return
        }

        if !isDirectLoopback, path == "/mcp", !isPrivileged, let oauth = _snapshotOAuthService {
            let scheme = headers["x-forwarded-proto"]?.lowercased() == "https" || isCloudflareProxy ? "https" : "http"
            if let host = headers["host"] {
                let canonical = isCloudflareProxy ? NeoYDeploymentSettingsStore.load().publicOrigin : nil
                sendHTTP(connection: connection, status: 401, body: nil,
                         extraHeaders: oauth.challengeHeaders(origin: canonical ?? "\(scheme)://\(host)"))
                return
            }
        }

        if method == "GET", path == "/vnc" {
            let wsAuthorized = (_snapshotPrivilegedAccessToken != nil && wsToken == _snapshotPrivilegedAccessToken) ||
                (_snapshotOAuthService?.isAuthorizedBearer(wsToken) == true)
            guard wsAuthorized,
                  headers["upgrade"]?.lowercased() == "websocket",
                  headers["sec-websocket-protocol"]?.split(separator: ",")
                    .contains(where: { $0.trimmingCharacters(in: .whitespaces) == "binary" }) == true,
                  let key = headers["sec-websocket-key"] else {
                sendHTTP(connection: connection, status: 403, body: nil)
                return
            }
            VNCWebSocketProxy.shared.accept(connection, key: key)
            return
        }

        // Bootstrap contains local agent rules and absolute Skill paths. Protect
        // it separately from the public static-file policy. Query tokens cannot
        // authorize remote access to this endpoint; require a Bearer header.
        if path == "/xchat/bootstrap" {
            let bearerAuthorized = bearerToken != nil &&
                ((_snapshotPrivilegedAccessToken != nil && bearerToken == _snapshotPrivilegedAccessToken) ||
                 (_snapshotOAuthService?.isAuthorizedBearer(bearerToken) == true))
            guard isDirectLoopback || bearerAuthorized else {
                sendHTTP(connection: connection, status: 401, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
        }

        // Opt-in owner-browser routes. Machine auth and OAuth retain their original paths.
        let personalHost = headers["host"] == NeoPersonalBrowser.host
        let personalPolicy = personalHost ? personalBrowser.policy() : nil
        // Browser navigation to the personal domain opens the launcher.
        // The machine-readable GET / MCP discovery response is unchanged.
        if personalHost && (path != "/" || personalPolicy != nil) && NeoMiniAppsPage.owns(path, method: method, headers: headers) {
            guard requestTarget == path else {
                sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: NeoMiniAppsPage.security)
                return
            }
            let reply = NeoMiniAppsPage.page(path, method: method, headers: headers, enabled: personalPolicy != nil) { refresh in
                personalBrowser.proof(cookie: headers["cookie"], refresh: refresh)
            }
            sendHTTP(connection: connection, status: reply.status, body: reply.body,
                     contentType: "text/html; charset=utf-8", extraHeaders: reply.headers)
            return
        }
        if personalHost && NeoMiniAppHost.owns(path) {
            guard personalPolicy != nil, requestTarget == path else {
                sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: NeoMiniAppHost.security)
                return
            }
            let requestBody = body, range = rangeHeader, requestHeaders = headers, browser = personalBrowser
            let host = NeoMiniAppHost(home: NeoYPaths.layout.home)
            let task = Task {
                defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                switch await host.respond(method: method, path: path, headers: requestHeaders, body: requestBody, owner: {
                    browser.proof(cookie: requestHeaders["cookie"], refresh: $0)
                }) {
                case .reply(let reply):
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: reply.contentType, extraHeaders: reply.headers)
                case .file(let root, let file):
                    self.serveStaticFile(relativePath: file, root: root, rangeHeader: range, headOnly: false, connection: connection,
                                         mimeOverride: file.hasSuffix(".mov") ? "video/mp4" : nil)
                }
            }
            UnifiedGatewayInFlight.shared.install(task, for: connection)
            return
        }
        if personalHost && NeoSpriteStudioLive.owns(path) {
            let page = NeoSpriteStudioLive.reply(method: method, path: path, target: requestTarget,
                headers: headers, enabled: personalPolicy != nil, root: studioLiveRoot) { refresh in
                    personalBrowser.proof(cookie: headers["cookie"], refresh: refresh)
                }
            sendHTTP(connection: connection, status: page.status, body: page.body,
                     contentType: page.type, extraHeaders: page.headers)
            return
        }
        if personalHost && RecordingPlanSite.owns(path) {
            guard personalPolicy != nil, let route = RecordingPlanSite.route(path) else {
                sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: RecordingPlanSite.security)
                return
            }
            if route == .page {
                let page = RecordingPlanSite.page(method: method, path: path, headers: headers) { refresh in
                    personalBrowser.proof(cookie: headers["cookie"], refresh: refresh)
                }
                sendHTTP(connection: connection, status: page.status, body: page.body,
                         contentType: page.contentType, extraHeaders: page.headers)
                return
            }
            if let failure = RecordingPlanSite.rejection(route, method: method, headers: headers, body: body, authenticated: {
                personalBrowser.proof(cookie: headers["cookie"], refresh: false) != nil
            }) {
                sendHTTP(connection: connection, status: failure.status, body: failure.body,
                         contentType: failure.contentType, extraHeaders: failure.headers)
                return
            }
            let requestBody = body
            let range = rangeHeader
            let task = Task { @MainActor in
                defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                switch route {
                case .status:
                    let reply = RecordingPlanSite.json(RecordingPlanSite.statusObject())
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: reply.contentType, extraHeaders: reply.headers)
                case .command:
                    let reply = await RecordingPlanSite.perform(requestBody ?? Data())
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: reply.contentType, extraHeaders: reply.headers)
                case .media(let id):
                    guard let url = await RecordingPlanSite.playableURL(id), !url.lastPathComponent.hasPrefix(".") else {
                        self.sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: RecordingPlanSite.security)
                        return
                    }
                    // Chrome will not play video/quicktime; H.264/AAC takes play as MP4.
                    let ext = url.pathExtension.lowercased()
                    self.serveStaticFile(relativePath: url.lastPathComponent, root: url.deletingLastPathComponent(),
                                         rangeHeader: range, headOnly: method == "HEAD", connection: connection,
                                         mimeOverride: ext == "mov" || ext == "m4v" ? "video/mp4" : nil)
                case .page:
                    break
                }
            }
            UnifiedGatewayInFlight.shared.install(task, for: connection)
            return
        }
        if personalHost && NeoStyleWorkshop.owns(path) {
            func deliver(_ r: NeoStyleWorkshop.Reply) {
                self.sendHTTP(connection: connection, status:r.status, body:r.body, contentType:r.contentType, extraHeaders:r.headers)
            }
            guard personalPolicy != nil, requestTarget == path else { deliver(.init(status:404)); return }
            guard let action = NeoStyleWorkshop.action(path) else {
                deliver(NeoStyleWorkshop.page(path,method,headers) { refresh in
                    personalBrowser.proof(cookie:headers["cookie"],refresh:refresh)
                })
                return
            }
            if let code = NeoStyleWorkshop.reject(action,method,headers,body,{
                personalBrowser.proof(cookie:headers["cookie"],refresh:false) != nil
            }) {deliver(.init(status:code));return}
            guard let body, let command = NeoStyleWorkshop.command(action,body) else {deliver(.init(status:422));return}
            guard let bridge=personalBrowser.bridgeKey() else {deliver(.init(status:503));return}
            let task = Task.detached(priority:.userInitiated) {
                defer {UnifiedGatewayInFlight.shared.clear(for:connection)}
                deliver(await NeoStyleWorkshop.forward(action,command,bridge,self.personalAdapterPort))
            }
            UnifiedGatewayInFlight.shared.install(task,for:connection)
            return
        }
        if personalHost && DigitalHumanSite.owns(path) {
            guard personalPolicy != nil, let route = DigitalHumanSite.route(path) else {
                sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: DigitalHumanSite.security)
                return
            }
            if route == .page {
                let page = DigitalHumanSite.page(method: method, path: path, headers: headers) { refresh in
                    personalBrowser.proof(cookie: headers["cookie"], refresh: refresh)
                }
                sendHTTP(connection: connection, status: page.status, body: page.body,
                         contentType: page.contentType, extraHeaders: page.headers)
                return
            }
            if let failure = DigitalHumanSite.rejection(route, method: method, headers: headers, body: body, authenticated: {
                personalBrowser.proof(cookie: headers["cookie"], refresh: false) != nil
            }) {
                sendHTTP(connection: connection, status: failure.status, body: failure.body,
                         contentType: failure.contentType, extraHeaders: failure.headers)
                return
            }
            let requestBody = body
            let range = rangeHeader
            let task = Task { @MainActor in
                defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                switch route {
                case .status:
                    let reply = DigitalHumanSite.json(DigitalHumanSite.statusObject())
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: reply.contentType, extraHeaders: reply.headers)
                case .command:
                    let reply = await DigitalHumanSite.perform(requestBody ?? Data())
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: reply.contentType, extraHeaders: reply.headers)
                case .media(let id):
                    guard let url = DigitalHumanLab.shared.mediaURL(id), !url.lastPathComponent.hasPrefix(".") else {
                        self.sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: DigitalHumanSite.security)
                        return
                    }
                    // Chrome will not play video/quicktime; H.264/AAC files play as MP4.
                    let ext = url.pathExtension.lowercased()
                    self.serveStaticFile(relativePath: url.lastPathComponent, root: url.deletingLastPathComponent(),
                                         rangeHeader: range, headOnly: method == "HEAD", connection: connection,
                                         mimeOverride: ext == "glb" ? "model/gltf-binary" : (ext == "mov" || ext == "m4v" ? "video/mp4" : nil))
                case .page:
                    break
                }
            }
            UnifiedGatewayInFlight.shared.install(task, for: connection)
            return
        }
        if personalHost && NeoSpriteStudioWeb.owns(path) {
            if let styleAction = NeoSpriteStudioAppearance.action(path) {
                if let failure = NeoSpriteStudioAppearance.rejection(styleAction, method: method, target: requestTarget,
                    headers: headers, body: body, enabled: personalPolicy != nil, authenticate: {
                        personalBrowser.proof(cookie: headers["cookie"], refresh: false) != nil
                    }) {
                    sendHTTP(connection: connection, status: failure.status, body: nil, extraHeaders: failure.headers)
                    return
                }
                let secure = NeoSpriteStudioWeb.Reply(status: 200).headers
                guard let body, let operation = try? NeoSpriteStudioAppearance.operation(styleAction, body: body) else {
                    sendHTTP(connection: connection, status: 422, body: nil, extraHeaders: secure)
                    return
                }
                guard let appearance = spriteAppearance else {
                    sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: secure)
                    return
                }
                let bridge = personalBrowser.bridgeKey()
                let task = Task.detached(priority: .userInitiated) {
                    defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                    let reply = await NeoSpriteStudioAppearance.request(operation, store: appearance, bridge: bridge,
                        adapterPort: self.personalAdapterPort, gnmRoot: self.studioGNMRoot)
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: reply.contentType, extraHeaders: reply.headers)
                }
                UnifiedGatewayInFlight.shared.install(task, for: connection)
                return
            }

            if let action = NeoSpriteStudioGNM.action(path) {
                if let failure = NeoSpriteStudioGNM.rejection(action, method: method, target: requestTarget,
                    headers: headers, body: body, enabled: personalPolicy != nil, authenticate: {
                        personalBrowser.proof(cookie: headers["cookie"], refresh: false) != nil
                    }) {
                    sendHTTP(connection: connection, status: failure.status, body: nil, extraHeaders: failure.headers)
                    return
                }
                let secure = NeoSpriteStudioWeb.Reply(status: 200).headers
                guard let body, let fields = try? NeoSpriteStudioGNM.fields(action, body: body) else {
                    sendHTTP(connection: connection, status: 422, body: nil, extraHeaders: secure)
                    return
                }
                guard let bridge = personalBrowser.bridgeKey() else {
                    sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: secure)
                    return
                }
                let task = Task.detached(priority: .userInitiated) {
                    defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                    do {
                        let reply = try await NeoSpriteStudioGNM.request(
                            action, fields: fields, bridge: bridge, port: self.personalAdapterPort, root: self.studioGNMRoot
                        )
                        self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                      contentType: reply.contentType, extraHeaders: reply.headers)
                    } catch {
                        self.sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: secure)
                    }
                }
                UnifiedGatewayInFlight.shared.install(task, for: connection)
                return
            }
            if let operation = NeoSpriteStudioConcepts.action(path) {
                if let failure = NeoSpriteStudioConcepts.rejection(operation, method: method, target: requestTarget,
                    headers: headers, body: body, enabled: personalPolicy != nil, authenticate: {
                        personalBrowser.proof(cookie: headers["cookie"], refresh: false) != nil
                    }) {
                    sendHTTP(connection: connection, status: failure.status, body: nil, extraHeaders: failure.headers)
                    return
                }
                let secure = NeoSpriteStudioWeb.Reply(status: 200).headers
                guard let body, let command = try? NeoSpriteStudioConcepts.command(
                    operation, body: body, requestKey: headers["x-neo-studio-request"],
                    contentType: headers["content-type"]
                ) else {
                    sendHTTP(connection: connection, status: 422, body: nil, extraHeaders: secure)
                    return
                }
                guard let bridge = personalBrowser.bridgeKey() else {
                    sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: secure)
                    return
                }
                let task = Task.detached(priority: .userInitiated) {
                    defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                    do {
                        let response = try await NeoSpriteStudioConcepts.request(
                            operation, command: command, bridge: bridge, port: self.personalAdapterPort
                        )
                        self.sendHTTP(connection: connection, status: response.status, body: response.body,
                                      contentType: "application/json; charset=utf-8", extraHeaders: secure)
                    } catch {
                        self.sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: secure)
                    }
                }
                UnifiedGatewayInFlight.shared.install(task, for: connection)
                return
            }
            if NeoSpriteStudioWeb.processesStill(path) {
                if let failure = NeoSpriteStudioWeb.stillRejection(method: method, target: requestTarget,
                    headers: headers, body: body, enabled: personalPolicy != nil, authenticate: {
                        personalBrowser.proof(cookie: headers["cookie"], refresh: false) != nil
                    }) {
                    sendHTTP(connection: connection, status: failure.status, body: nil, extraHeaders: failure.headers)
                } else if let body {
                    let task = Task.detached(priority: .userInitiated) {
                        let result = path == NeoSpriteStudioWeb.faceFit
                            ? await NeoSpriteStudioWeb.fitFace(body)
                            : NeoSpriteStudioWeb.removeBackground(body)
                        self.sendHTTP(connection: connection, status: result.status, body: result.body,
                                      contentType: result.contentType, extraHeaders: result.headers)
                        UnifiedGatewayInFlight.shared.clear(for: connection)
                    }
                    UnifiedGatewayInFlight.shared.install(task, for: connection)
                }
                return
            }
            let page = NeoSpriteStudioWeb.reply(method: method, path: path, headers: headers,
                                                enabled: personalPolicy != nil, releaseRoot: studioReleaseRoot) { refresh in
                personalBrowser.proof(cookie: headers["cookie"], refresh: refresh)
            }
            sendHTTP(connection: connection, status: page.status, body: page.body,
                     contentType: page.contentType, extraHeaders: page.headers)
            return
        }
        if personalHost && (path == "/personal/login" || path == "/dots" || path.hasPrefix("/dots/api/")) {
            guard let personalPolicy else {
                sendHTTP(connection: connection, status: 404, body: nil)
                return
            }
            let noStore = ["Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
                           "X-Content-Type-Options": "nosniff", "Cross-Origin-Opener-Policy": "same-origin"]
            let loginSecurity = noStore.merging(["Referrer-Policy":"same-origin", "Content-Security-Policy":
                 "default-src 'none'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'; worker-src 'none'; style-src '\(NeoPersonalBrowser.loginStyleHash)'"]) { _,replacement in replacement }
            if path == "/personal/login" {
                guard NeoPersonalBrowser.navigation(headers) else {
                    sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                    return
                }
                let query = URLComponents(string: NeoPersonalBrowser.origin + requestTarget)?.queryItems ?? []
                let intended = NeoPersonalBrowser.loginTarget(query.first(where: { $0.name == "return" })?.value, policy: personalPolicy)
                if method == "POST" {
                    guard headers["origin"] == NeoPersonalBrowser.origin,
                          headers["content-type"] == "application/x-www-form-urlencoded",
                          let body, body.count <= 640, let form = String(data: body, encoding: .utf8),
                          let fields = URLComponents(string: NeoPersonalBrowser.origin + "/?" + form)?.queryItems else {
                        sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                        return
                    }
                    let target = NeoPersonalBrowser.loginTarget(fields.first(where: { $0.name == "return" })?.value, policy: personalPolicy)
                    guard let code = fields.first(where: { $0.name == "code" })?.value, let cookie = personalBrowser.login(code: code) else {
                        sendHTTP(connection: connection, status: 303, body: nil,
                                 extraHeaders: noStore.merging(["Location":NeoPersonalBrowser.loginLocation(target, retry:true)]) { x,_ in x })
                        return
                    }
                    sendHTTP(connection: connection, status: 303, body: nil,
                             extraHeaders: noStore.merging(["Location":target, "Set-Cookie":cookie]) { x,_ in x })
                    return
                }
                guard method == "GET" else { sendHTTP(connection: connection, status: 405, body: nil); return }
                let failed = query.contains { $0.name == "retry" && $0.value == "1" }
                let html = NeoPersonalBrowser.loginHTML(target: intended, failed: failed)
                var h = loginSecurity
                if personalBrowser.proof(cookie: headers["cookie"], refresh: false) == nil {
                    h["Set-Cookie"] = NeoPersonalBrowser.cookie("", clear: true)
                }
                sendHTTP(connection: connection, status: 200, body: Data(html.utf8), contentType: "text/html; charset=utf-8", extraHeaders: h)
                return
            }
            guard requestTarget == path else {
                sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: noStore)
                return
            }
            let cors = noStore.merging(["Access-Control-Allow-Origin":"null", "Vary":"Origin"]) { x,_ in x }
            var cap: String?
            var renewedCookie: String?
            if path == "/dots" {
                guard method == "GET", NeoPersonalBrowser.navigation(headers) else {
                    sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                    return
                }
                guard let proof = personalBrowser.proof(cookie: headers["cookie"], refresh: true) else {
                    sendHTTP(connection: connection, status: 303, body: nil,
                             extraHeaders: noStore.merging(["Location":"/personal/login"]) { x,_ in x })
                    return
                }
                cap = proof.capability; renewedCookie = proof.cookie
            } else {
                let routes = ["/dots/api/state":"GET", "/dots/api/answer":"POST", "/dots/api/steer":"POST",
                             "/dots/api/delete-steer":"POST", "/dots/api/delete-archive":"POST",
                             "/dots/api/close":"POST", "/dots/api/mode":"POST", "/dots/api/prompt":"POST", "/dots/api/logout":"POST"]
                guard let expected = routes[path], headers["origin"] == "null" else {
                    sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                    return
                }
                if method == "OPTIONS" && headers["access-control-request-method"] == expected {
                    sendHTTP(connection: connection, status: 204, body: nil, extraHeaders: cors.merging([
                        "Access-Control-Allow-Methods":expected, "Access-Control-Allow-Headers":"authorization, content-type"
                    ]) { x,_ in x })
                    return
                }
                guard method == expected, let supplied = NeoPersonalUpstream.capability(headers),
                      personalBrowser.validate(cap: supplied, revoke: path == "/dots/api/logout", active: method == "POST") else {
                    sendHTTP(connection: connection, status: 401, body: nil, extraHeaders: cors)
                    return
                }
                if path == "/dots/api/logout" {
                    sendHTTP(connection: connection, status: 200, body: Data("{\"ok\":true}".utf8),
                             contentType: "application/json", extraHeaders: cors)
                    return
                }
            }
            guard let bridge = personalBrowser.bridgeKey() else {
                sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: path == "/dots" ? noStore : cors)
                return
            }
            let forwardCap = cap, forwardCookie = renewedCookie, contentType = headers["content-type"]
            let task = Task.detached(priority: .userInitiated) {
                defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                do {
                    var req = URLRequest(url: URL(string: "http://127.0.0.1:\(self.personalAdapterPort)" + path)!, timeoutInterval: 35)
                    req.httpMethod = method
                    req.setValue(NeoPersonalBrowser.host, forHTTPHeaderField: "Host")
                    req.setValue(bridge, forHTTPHeaderField: "X-Neo-Personal-Gateway")
                    if let forwardCap { req.setValue(forwardCap, forHTTPHeaderField: "X-Neo-Dots-Capability") }
                    else { req.setValue("null", forHTTPHeaderField: "Origin") }
                    if method == "POST" {
                        req.httpBody = body
                        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
                    }
                    let (bytes, response) = try await NeoPersonalUpstream.session.data(for: req)
                    guard let http = response as? HTTPURLResponse, bytes.count <= 18 * 1024 * 1024 else { throw URLError(.badServerResponse) }
                    var out = path == "/dots" ? noStore : cors
                    for name in ["Content-Security-Policy", "X-Frame-Options"] {
                        out[name] = http.value(forHTTPHeaderField: name)
                    }
                    if path == "/dots" && http.statusCode == 200 {
                        guard out["Content-Security-Policy"]?.hasPrefix("sandbox allow-scripts") == true,
                              out["Content-Security-Policy"]?.contains("allow-same-origin") == false,
                              out["X-Frame-Options"] == "DENY" else { throw URLError(.badServerResponse) }
                        out["Set-Cookie"] = forwardCookie
                    }
                    self.sendHTTP(connection: connection, status: http.statusCode, body: bytes,
                                  contentType: http.value(forHTTPHeaderField: "Content-Type") ?? "application/json", extraHeaders: out)
                } catch {
                    self.sendHTTP(connection: connection, status: 502, body: nil, extraHeaders: path == "/dots" ? noStore : cors)
                }
            }
            UnifiedGatewayInFlight.shared.install(task, for: connection)
            return
        }

        // Authenticated reverse-proxy edge. The browser has a scoped, HttpOnly
        // session; iPhone clients instead use their existing Bearer credential.
        // Never reuse a query token or expose a raw /api or /mobile/notify route.
        let gatewayBearer = bearerToken != nil && (
            (_snapshotPrivilegedAccessToken != nil && bearerToken == _snapshotPrivilegedAccessToken) ||
            (_snapshotOAuthService?.isAuthorizedBearer(bearerToken) == true))
        let centralDashboard = personalPolicy != nil && (path.hasPrefix("/dashboard/") || path.hasPrefix("/relay/"))
        let centralProof: NeoPersonalBrowser.Proof? =
            centralDashboard && (NeoPersonalBrowser.navigation(headers) || headers["sec-fetch-site"] == "same-origin")
            ? personalBrowser.proof(cookie: headers["cookie"], refresh: NeoPersonalBrowser.navigation(headers)) : nil
        let gatewayCSRF = centralDashboard ? centralProof?.dashboardCSRF : gatewayBrowserSessions.csrf(cookieHeader:headers["cookie"]){ principal in
            self._snapshotOAuthService?.browserPrincipalIsActive(principal) == true
        }
        let gatewayBrowser = gatewayCSRF != nil
        if path == "/dashboard" && method == "GET" {
            sendHTTP(connection:connection,status:302,body:nil,
                extraHeaders:["Location":"/dashboard/","Cache-Control":"no-store"])
            return
        }
        if UnifiedGatewayRoute.needsDashboardLogin(method:method,path:path,
                                                   browserAuthorized:gatewayBrowser,
                                                   bearerAuthorized:gatewayBearer) {
            sendHTTP(connection:connection,status:302,body:nil,
                extraHeaders:["Location":centralDashboard ? NeoPersonalBrowser.loginLocation("/dashboard/") : "/dashboard/login","Cache-Control":"no-store"])
            return
        }
        // A registered node or a local authenticated CLI can open the browser
        // without copying the Master token. Only a 60-second, one-use ticket
        // crosses into the browser, in the fragment (never HTTP query/logs).
        if path == "/dashboard/ticket" {
            guard method=="POST", gatewayBearer,
                  let principal=_snapshotOAuthService?.browserPrincipal(bearerToken,remember:true),
                  let ticket=gatewayBrowserSessions.ticket(principal:principal) else {
                sendHTTP(connection:connection,status:401,body:nil,extraHeaders:["Cache-Control":"no-store"]);return
            }
            let data=try? JSONSerialization.data(withJSONObject:["ticket":ticket,"expires_in":60])
            sendHTTP(connection:connection,status:200,body:data,extraHeaders:["Cache-Control":"no-store","Pragma":"no-cache"]);return
        }
        if path == "/dashboard/connect" {
            let security=["Cache-Control":"no-store","Referrer-Policy":"no-referrer","X-Frame-Options":"DENY",
                "Content-Security-Policy":"default-src 'none'; script-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"]
            if method=="GET" {
                let page="""
                <!doctype html><meta charset="utf-8"><title>Connect Neo Dashboard</title>
                <form action="/dashboard/connect" method="post" id="handoff"><input type="hidden" name="ticket" id="ticket"></form>
                <p id="message">Connecting registered Neo device…</p>
                <script>const raw=location.hash.slice(1);history.replaceState(null,'',location.pathname);
                const p=new URLSearchParams(raw);const t=raw.includes('=')?p.get('ticket'):raw;
                if(/^[A-Za-z0-9_-]{32,128}$/.test(t||'')){
                  const form=document.getElementById('handoff');document.getElementById('ticket').value=t;
                  for(const name of ['repo','id'])if(p.has(name)){const input=document.createElement('input');input.type='hidden';input.name=name;input.value=p.get(name);form.append(input);}
                  form.submit();}
                else{document.getElementById('message').textContent='Open Neo Dashboard again from your registered device.';}</script>
                """
                sendHTTP(connection:connection,status:200,body:Data(page.utf8),contentType:"text/html; charset=utf-8",extraHeaders:security);return
            }
            let scheme=isCloudflareProxy || headers["x-forwarded-proto"]=="https" ? "https" : "http"
            let origin="\(scheme)://\(headers["host"] ?? "")"
            guard method=="POST",headers["origin"]==origin,(body?.count ?? 0)<=1024,
                headers["content-type"]?.lowercased().hasPrefix("application/x-www-form-urlencoded")==true,
                let body,let form=String(data:body,encoding:.utf8),
                let items=URLComponents(string:"?"+form)?.queryItems,
                let ticket=items.first(where:{$0.name=="ticket"})?.value,
                let destination=UnifiedGatewayRoute.dashboardHandoffDestination(repo:items.first(where:{$0.name=="repo"})?.value,id:items.first(where:{$0.name=="id"})?.value),
                let loggedIn=gatewayBrowserSessions.redeem(ticket,validate:{ principal in
                    self._snapshotOAuthService?.browserPrincipalIsActive(principal)==true
                }) else{
                    sendHTTP(connection:connection,status:401,body:Data("Dashboard handoff expired or invalid. Open it again from Neo.".utf8),
                        contentType:"text/plain; charset=utf-8",extraHeaders:security);return
                }
            let onward = centralDashboard && centralProof == nil ? NeoPersonalBrowser.loginLocation(destination) : destination
            let handoffHeaders = centralDashboard ? ["Location":onward] : ["Location":onward,"Set-Cookie":loggedIn.cookie]
            sendHTTP(connection:connection,status:303,body:nil,
                extraHeaders:security.merging(handoffHeaders){_,new in new});return
        }
        if path == "/dashboard/logout" {
            let scheme=isCloudflareProxy || headers["x-forwarded-proto"]=="https" ? "https" : "http"
            guard method=="POST",let csrf=gatewayCSRF,headers["x-neo-csrf"]==csrf,
                headers["origin"]=="\(scheme)://\(headers["host"] ?? "")",
                (centralDashboard ? personalBrowser.validate(cap: csrf, revoke:true, scope:"dashboard-v1")
                                  : gatewayBrowserSessions.logout(cookieHeader:headers["cookie"])) else{
                    sendHTTP(connection:connection,status:401,body:nil,extraHeaders:["Cache-Control":"no-store"]);return
                }
            sendHTTP(connection:connection,status:204,body:nil,extraHeaders:["Cache-Control":"no-store",
                "Set-Cookie":centralDashboard ? NeoPersonalBrowser.cookie("",clear:true) : "neo_gateway_session=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0"]);return
        }
        if path == "/dashboard/login" {
            if centralDashboard {
                sendHTTP(connection:connection,status:303,body:nil,extraHeaders:[
                    "Location":centralProof == nil ? NeoPersonalBrowser.loginLocation("/dashboard/") : "/dashboard/",
                    "Cache-Control":"no-store"])
                return
            }
            let html="""
                <!doctype html><html lang="en"><head><meta charset="utf-8">
                <meta name="viewport" content="width=device-width, initial-scale=1">
                <title>Neo Dashboard sign in</title></head><body>
                <main><h1>Neo Dashboard</h1><form action="/dashboard/login" method="post">
                <label>Neo access code <input type="password" name="access_code"
                autocomplete="current-password" required></label>
                <label><input type="checkbox" name="remember" value="yes"> Remember this trusted browser for up to 30 days</label>
                <button type="submit">Sign in</button></form></main></body></html>
                """
            if method == "GET" {
                sendHTTP(connection:connection,status:200,body:Data(html.utf8),contentType:"text/html; charset=utf-8",
                    extraHeaders:["Cache-Control":"no-store","X-Frame-Options":"DENY"])
                return
            }
            guard method == "POST",(body?.count ?? 0)<=4096,
                  headers["content-type"]?.lowercased().hasPrefix("application/x-www-form-urlencoded")==true,
                  let body, let form=String(data:body,encoding:.utf8),
                  let password=URLComponents(string:"?"+form)?.queryItems?.first(where:{$0.name=="access_code"})?.value,
                  !password.isEmpty,
                  let principal = _snapshotOAuthService?.browserPrincipal(password,remember:
                    URLComponents(string:"?"+form)?.queryItems?.contains(where:{$0.name=="remember" && $0.value=="yes"})==true),
                  let loggedIn = gatewayBrowserSessions.login(principal:principal)
            else {
                // Keep the login form visible on an invalid access code.
                // Never echo credentials or distinguish authentication sources.
                let retry=html.replacingOccurrences(of:"</form>",with:
                    "</form><p role=\"alert\">Access code not accepted. Try again.</p>")
                sendHTTP(connection:connection,status:401,body:Data(retry.utf8),
                    contentType:"text/html; charset=utf-8",
                    extraHeaders:["Cache-Control":"no-store","X-Frame-Options":"DENY"])
                return
            }
            sendHTTP(connection:connection,status:303,body:nil,
                extraHeaders:["Location":"/dashboard/","Set-Cookie":loggedIn.cookie,
                              "Cache-Control":"no-store"])
            return
        }
        if path == "/dashboard/csrf" {
            guard method=="GET", let csrf=gatewayCSRF else {
                sendHTTP(connection:connection,status:401,body:nil,
                    extraHeaders:["Cache-Control":"no-store"]);return
            }
            sendJSON(connection:connection,status:200,json:["csrf":csrf]);return
        }
        // Add only Neos pool aliases (neo/<host>s) and their own response IDs; other model requests keep their old route.
        if let command = NeoDotsResponsesRoute.command(method: method, path: path, body: body,
                                                         idempotencyKey: headers["idempotency-key"]) {
            let noStore = ["Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"]
            guard personalHost, personalPolicy != nil, requestTarget == path,
                  loopbackConnection, isCloudflareProxy, headers["x-forwarded-proto"]?.lowercased() == "https",
                  headers["origin"] == nil, headers["sec-fetch-mode"] == nil,
                  UnifiedGatewayMobileHistory.isMasterOwnerBearer(bearerToken, masterToken: _snapshotPrivilegedAccessToken),
                  let bridge = personalBrowser.bridgeKey() else {
                sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                return
            }
            guard (method != "POST" || path != NeoDotsResponsesRoute.base ||
                   headers["content-type"]?.split(separator: ";").first?.lowercased() == "application/json") else {
                sendHTTP(connection: connection, status: 415, body: nil, extraHeaders: noStore)
                return
            }
            let task = Task.detached(priority: .userInitiated) {
                defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                do {
                    let reply = try await NeoDotsResponsesRoute.proxy(
                        command, bridge: bridge, port: self.personalAdapterPort
                    )
                    self.sendHTTP(connection: connection, status: reply.status, body: reply.body,
                                  contentType: "application/json", extraHeaders: noStore)
                } catch {
                    self.sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: noStore)
                }
            }
            UnifiedGatewayInFlight.shared.install(task, for: connection)
            return
        }
        if path.hasPrefix("/dashboard/") || path.hasPrefix("/relay/") || path.hasPrefix("/orchestrator-chat/") || path.hasPrefix("/neo-model/") {
            guard let route=UnifiedGatewayRoute.match(method:method,path:path,
                                                       browserAuthorized:gatewayBrowser,
                                                       bearerAuthorized:gatewayBearer) else {
                sendHTTP(connection:connection,status:gatewayBearer || gatewayBrowser ? 404 : 401,
                         body:nil,extraHeaders:["Cache-Control":"no-store"])
                return
            }
            // Report generation always requires browser CSRF, even when
            // the same request also carries a valid mobile Bearer credential.
            if gatewayBrowser && method != "GET" &&
                (!gatewayBearer || path == "/relay/api/execution-report") {
                let host=headers["host"] ?? ""
                let scheme=isCloudflareProxy || headers["x-forwarded-proto"]=="https" ? "https" : "http"
                guard headers["origin"]=="\(scheme)://\(host)",
                      let csrf=gatewayCSRF,headers["x-neo-csrf"]==csrf else {
                    sendHTTP(connection:connection,status:403,body:nil,
                             extraHeaders:["Cache-Control":"no-store"])
                    return
                }
                if centralDashboard, !personalBrowser.validate(cap: csrf, active:true, scope:"dashboard-v1") {
                    sendHTTP(connection:connection,status:401,body:nil,extraHeaders:["Cache-Control":"no-store"])
                    return
                }
            }
            if path == "/relay/api/events" && !gatewayBrowser {
                guard method == "GET",
                      UnifiedGatewayMobileHistory.canReadCanonicalHistory(bearerToken,
                        masterToken: _snapshotPrivilegedAccessToken,
                        enrolledMobile: _snapshotOAuthService?.isEnrolledMobileBearer(bearerToken) == true) else {
                    sendHTTP(connection: connection, status: 403, body: nil,
                             extraHeaders: ["Cache-Control": "no-store"])
                    return
                }
                guard let scope = UnifiedGatewayMobileHistory.query(
                    URLComponents(string: "http://localhost\(requestTarget)")?.queryItems ?? []
                ) else {
                    sendHTTP(connection: connection, status: 400, body: nil,
                             extraHeaders: ["Cache-Control": "no-store"])
                    return
                }
                let task = Task.detached(priority: .userInitiated) {
                    let result = await Self.fetchMobileJobHistory(job: scope.job, repository: scope.repository)
                    self.sendHTTP(connection: connection, status: result.status, body: result.body,
                                  extraHeaders: ["Cache-Control": "no-store"])
                    UnifiedGatewayInFlight.shared.clear(for: connection)
                }
                UnifiedGatewayInFlight.shared.install(task, for: connection)
                return
            }
            // Tests must never forward authenticated fixture requests to a live service.
            if fixtureLoopback {
                sendHTTP(connection:connection,status:418,body:nil,extraHeaders:["Cache-Control":"no-store"])
                return
            }
            // Forward only the original query string, not any client credentials.
            let query=URLComponents(string:"http://127.0.0.1"+requestTarget)?.percentEncodedQuery
            let immutableBody=body
            let requestContentType=headers["content-type"]
            let task=Task.detached(priority:.userInitiated) {
                await UnifiedGatewayStream.forward(connection:connection,method:method,target:route,
                                                   query:query,contentType:requestContentType,
                                                   idempotencyKey:headers["idempotency-key"],
                                                   body:immutableBody, browserCookie:centralProof?.cookie)
                UnifiedGatewayInFlight.shared.clear(for:connection)
            }
            UnifiedGatewayInFlight.shared.install(task,for:connection)
            return
        }

        if personalHost && (path.hasPrefix("/files/") || path.hasPrefix("/public/")) &&
            personalPolicy == nil && personalBrowser.isConfigured() {
            sendHTTP(connection:connection,status:503,body:nil,extraHeaders:["Cache-Control":"no-store"])
            return
        }
        let isolatedPublicFile = personalPolicy?.preservesPublicFiles == true && (path.hasPrefix("/files/") || path.hasPrefix("/public/"))
        let fileIsolationHeaders = isolatedPublicFile ? NeoPublicFileIsolation.headers : [:]
        if isolatedPublicFile && (headers["service-worker"] != nil || headers["sec-fetch-dest"] == "serviceworker") {
            sendHTTP(connection:connection,status:403,body:nil,extraHeaders:fileIsolationHeaders);return
        }
        if let policy = personalPolicy, !policy.preservesPublicFiles, path.hasPrefix("/files/") || path.hasPrefix("/public/") {
            guard ["GET", "HEAD"].contains(method), headers["service-worker"] == nil,
                  let segments = NeoPersonalBrowser.canonicalFile(path) else {
                sendHTTP(connection: connection, status: 404, body: nil); return
            }
            let topLevel = NeoPersonalBrowser.navigation(headers)
            let proof = topLevel ? personalBrowser.proof(cookie: headers["cookie"], refresh: true) : nil
            let access = NeoPersonalBrowser.fileAccess(path: path, policy: policy, topLevel: topLevel, signedIn: proof != nil)
            guard access != .denied else {
                if topLevel && proof == nil && policy.privateMounts.contains(segments[2]) {
                    sendHTTP(connection: connection, status: 303, body: nil, extraHeaders: ["Location":NeoPersonalBrowser.loginLocation(NeoPersonalBrowser.loginTarget(path, policy: policy)), "Cache-Control":"no-store"])
                } else { sendHTTP(connection: connection, status: 404, body: nil, extraHeaders: ["Cache-Control":"no-store"]) }
                return
            }
            let mount = (fixtureFileMounts ?? NeoYFileMounts.load())[segments[2]]
            if access == .ownerDownload, let mount, let page = NeoPersonalBrowser.directory(root: mount, segments: segments) {
                var listHeaders = ["Cache-Control":"no-store", "Referrer-Policy":"no-referrer",
                                   "Content-Security-Policy":"default-src 'none'; sandbox allow-top-navigation-by-user-activation; frame-ancestors 'none'"]
                listHeaders["Set-Cookie"] = proof?.cookie
                if method == "HEAD" { listHeaders["Content-Length"] = String(page.count) }
                self.sendHTTP(connection: connection, status: 200, body: method == "HEAD" ? nil : page,
                              contentType: "text/html; charset=utf-8", extraHeaders: listHeaders)
                return
            }
            if access == .ownerDownload && mount == nil {
                sendHTTP(connection: connection, status: 404, body: nil); return
            }
            guard let root = mount ?? _staticFileRoot else { sendHTTP(connection: connection, status: 404, body: nil); return }
            let relative = segments.dropFirst(mount == nil ? 2 : 3).joined(separator:"/")
            if access == .shared && topLevel && self.servePublishedMarkcutMarkdown(
                relativePath: relative, root: root, headers: headers, headOnly: method == "HEAD",
                connection: connection, personalShare: true) { return }
            self.serveStaticFile(relativePath: relative, root: root, rangeHeader: rangeHeader,
                                 headOnly: method == "HEAD", connection: connection,
                                 personalFile: access, renewalCookie: proof?.cookie)
            return
        }

        // A signed installation identity lets a paired phone verify a new
        // HTTPS origin without ever forwarding the previous issuer's token.
        if path == "/mobile/node-identity" {
            guard method == "GET", gatewayBearer else {
                sendHTTP(connection: connection, status: 403, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
            let challenges = URLComponents(string: "http://localhost" + requestTarget)?
                .queryItems?.filter { $0.name == "challenge" } ?? []
            guard challenges.count == 1, let challenge = challenges[0].value,
                  UUID(uuidString: challenge) != nil else {
                sendHTTP(connection: connection, status: 400, body: nil)
                return
            }
            guard let proof = try? NeoMobileNodeIdentity.response(challenge: challenge) else {
                sendHTTP(connection: connection, status: 500, body: nil)
                return
            }
            sendHTTP(connection: connection, status: 200, body: proof,
                     contentType: "application/json", extraHeaders: ["Cache-Control": "no-store"])
            return
        }

        if let expected = NeoMobileDotsGateway.methods[path] {
            let noStore = ["Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"]
            guard personalHost, personalPolicy != nil, method == expected, requestTarget == path,
                  loopbackConnection, isCloudflareProxy, headers["x-forwarded-proto"]?.lowercased() == "https",
                  headers["origin"] == nil, headers["sec-fetch-mode"] == nil,
                  let rawID = headers["x-neo-mobile-device"], let deviceID = UUID(uuidString: rawID),
                  _snapshotOAuthService?.permitsPersonalCode(bearerToken, deviceID: deviceID) == true,
                  let bridge = personalBrowser.bridgeKey() else {
                sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                return
            }
            guard (method == "GET" || headers["content-type"]?.lowercased() == "application/json"),
                  let forward = NeoMobileDotsGateway.call(path: path, body: body) else {
                sendHTTP(connection: connection, status: 422, body: nil, extraHeaders: noStore)
                return
            }
            let task = Task.detached(priority: .userInitiated) {
                defer { UnifiedGatewayInFlight.shared.clear(for: connection) }
                do {
                    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(self.personalAdapterPort)/dots/api/\(forward.route)")!,
                                             timeoutInterval: 12)
                    request.httpMethod = method
                    request.setValue(NeoPersonalBrowser.host, forHTTPHeaderField: "Host")
                    request.setValue("null", forHTTPHeaderField: "Origin")
                    request.setValue(bridge, forHTTPHeaderField: "X-Neo-Personal-Gateway")
                    if let input = forward.body {
                        request.httpBody = input
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                    let (data, response) = try await NeoPersonalUpstream.session.data(for: request)
                    guard let http = response as? HTTPURLResponse, data.count <= 65_536,
                          http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/json") == true else {
                        throw URLError(.badServerResponse)
                    }
                    self.sendHTTP(connection: connection, status: http.statusCode, body: data,
                                  contentType: "application/json", extraHeaders: noStore)
                } catch {
                    self.sendHTTP(connection: connection, status: 502, body: nil, extraHeaders: noStore)
                }
            }
            UnifiedGatewayInFlight.shared.install(task, for: connection)
            return
        }

        if path == "/mobile/personal/sign-in-code" || path == "/mobile/actions/get-code" {
            let noStore = ["Cache-Control": "no-store", "Pragma": "no-cache",
                           "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer"]
            guard personalHost, personalPolicy != nil, method == "POST", requestTarget == path,
                  loopbackConnection, isCloudflareProxy, headers["x-forwarded-proto"]?.lowercased() == "https",
                  headers["origin"] == nil, headers["sec-fetch-mode"] == nil,
                  headers["content-type"]?.lowercased() == "application/json",
                  let body, body.count <= 256,
                  let object = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let rawID = path == "/mobile/actions/get-code"
                    ? (object.isEmpty || object == ["bindExisting":"true"] ? headers["x-neo-mobile-device"] : nil)
                    : (object.count == 1 ? object["deviceId"] : nil),
                  let deviceID = UUID(uuidString: rawID), let oauth = _snapshotOAuthService else {
                sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                return
            }
            if !oauth.permitsPersonalCode(bearerToken, deviceID: deviceID, signInOnly: true) {
                guard path == "/mobile/actions/get-code", object == ["bindExisting":"true"] else {
                    sendHTTP(connection: connection, status: 403, body: nil, extraHeaders: noStore)
                    return
                }
                let result = oauth.requestPersonalCodeApproval(bearerToken, deviceID: deviceID)
                sendHTTP(connection: connection, status: result.status, body: result.body,
                         contentType: result.contentType, extraHeaders: noStore)
                return
            }
            guard let ticket = personalBrowser.mintLocalCode(mobile: true) else {
                sendHTTP(connection: connection, status: 503, body: nil, extraHeaders: noStore)
                return
            }
            let duration = max(1, min(120, Int(ticket.expiresAt.timeIntervalSinceNow)))
            let response = try? JSONSerialization.data(withJSONObject: ["code": ticket.digits, "expiresIn": duration])
            sendHTTP(connection: connection, status: 200, body: response,
                     contentType: "application/json", extraHeaders: noStore)
            return
        }

        // Mobile device registration is protected by the Master Access Code.
        // Notification submission is strictly loopback-only. Neither is MCP.
        if path.hasPrefix("/mobile/") && path != "/mobile/pair/request" && path != "/mobile/pair/status" {
            guard NeoYMobileDeviceNotifications.actions.contains(where: { $0.0 == method && $0.1 == path }) else {
                sendHTTP(connection: connection, status: 404, body: nil)
                return
            }
            let masterCode = _snapshotPrivilegedAccessToken
            let deviceID: String? = (path == NeoYMobileDeviceNotifications.registration ||
                path == NeoYMobileDeviceNotifications.acquireEscalations) &&
                (body?.count ?? 0)<=524_288 ? body.flatMap{(try? JSONSerialization.jsonObject(with:$0) as? [String:Any])?["deviceId"] as? String}:nil
            guard NeoYMobileDeviceNotifications.allowed(path: path, isLocal: isDirectLoopback,
                                                 headers: headers, masterAccessCode: masterCode,
                                                 registeredMobileBearer:_snapshotOAuthService?.isRegisteredMobileBearer(bearerToken,deviceID:deviceID)==true) else {
                sendHTTP(connection: connection, status: 403, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
            if method == "POST" && headers["content-type"]?.lowercased().hasPrefix("application/json") != true {
                sendHTTP(connection: connection, status: 415, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
            if (body?.count ?? 0) > 524_288 {
                sendHTTP(connection: connection, status: 413, body: nil,
                         extraHeaders: ["Cache-Control": "no-store"])
                return
            }
        }

        if let route = _snapshotHTTPRoutes["\(method) \(path)"] {
            let query = URLComponents(string: "http://localhost\(requestTarget)")?.queryItems ?? []
            var queryValues: [String: String] = [:]
            for item in query {
                if let value = item.value { queryValues[item.name] = value }
            }
            Task {
                let response = await route(method, headers, queryValues, body)
                sendHTTP(connection: connection, status: response.status, body: response.body,
                          contentType: response.contentType ?? "application/json",
                          extraHeaders: (path == "/xchat/bootstrap" || path.hasPrefix("/mobile/"))
                            ? ["Cache-Control": "no-store"] : fileIsolationHeaders)
            }
            return
        }

        // Files are publicly readable by browser-embedded players.
        if method == "OPTIONS" {
            let filePreflight = path.hasPrefix("/files/") || path.hasPrefix("/public/")
            sendHTTP(connection: connection, status: 204, body: nil,
                     extraHeaders: filePreflight ? [
                        "Access-Control-Allow-Origin": "*",
                        "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
                        "Access-Control-Allow-Headers": "Range"
                     ].merging(fileIsolationHeaders){ _,v in v } : [:])
            return
        }

        switch (method, path) {
        case ("GET", _) where path.hasPrefix("/mcp/rest/"):
            guard let restRoute else {
                sendJSON(connection: connection, status: 404, json: ["error": "Invalid REST tool path"])
                return
            }
            let query = URLComponents(string: "http://localhost\(requestTarget)")?.queryItems ?? []
            let rawArgs = query.first(where: { $0.name == "args" })?.value
            let arguments: [String: Any]
            if let rawArgs {
                guard let data = rawArgs.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    sendJSON(connection: connection, status: 400, json: ["error": "args must be a JSON object"])
                    return
                }
                arguments = object
            } else {
                arguments = [:]
            }
            let rpc: [String: Any]
            if let tool = restRoute.tool {
                rpc = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                       "params": ["name": tool, "arguments": arguments]]
            } else {
                rpc = ["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": [:]]
            }
            handleMCPPostNonisolated(
                body: try? JSONSerialization.data(withJSONObject: rpc),
                connection: connection, isLocal: isDirectLoopback, authorized: isPrivileged,
                masterAuthorized: _snapshotPrivilegedAccessToken != nil
                    && restRoute.token == _snapshotPrivilegedAccessToken,
                principal: presentedToken.map {
                    SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined()
                }
            )

        case ("POST", "/mcp"):
            handleMCPPostNonisolated(
                body: body,
                connection: connection,
                isLocal: isDirectLoopback,
                authorized: isPrivileged,
                masterAuthorized: bearerToken != nil && _snapshotPrivilegedAccessToken != nil && bearerToken == _snapshotPrivilegedAccessToken,
                mobileBearer: bearerToken,
                principal: presentedToken.map { token in SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined() }
            )

        case ("GET", "/mcp"):
            // RFC 9110 requires Allow on 405; MCP clients use it to detect POST-only transport.
            sendHTTP(connection: connection, status: 405, body: nil,
                     extraHeaders: ["Allow": "POST, DELETE, OPTIONS"])

        case ("DELETE", "/mcp"):
            sendHTTP(connection: connection, status: 200, body: nil)

        case ("GET", "/"):
            let info: [String: Any] = [
                "name": _snapshotName,
                "mcp_endpoint": "/mcp",
                "protocol": "MCP (Streamable HTTP)"
            ]
            sendJSON(connection: connection, status: 200, json: info)

        default:
            let immutableRangeHeader = rangeHeader
            let immutableFileHeaders = headers
            // Static file serving: GET/HEAD /files/... (alias /public/... kept for compatibility)
            if ["GET", "HEAD"].contains(method),
               let decoded = path.removingPercentEncoding,
               ["/files/_neoy/", "/public/_neoy/"].contains(where: { decoded.hasPrefix($0) }) {
                sendHTTP(connection: connection, status: 404, body: nil, extraHeaders:fileIsolationHeaders)
            } else if ["GET", "HEAD"].contains(method),
               path.hasPrefix("/files/"),
               let tail = path.removingPercentEncoding?.dropFirst("/files/".count),
               let slash = tail.firstIndex(of: "/"),
               let mount = (fixtureFileMounts ?? NeoYFileMounts.load())[String(tail[..<slash])] {
                serveRustOrSwift(method: method, path: path, requestHeaders: immutableFileHeaders,
                                 connection: connection, publicIsolation:isolatedPublicFile) { [weak self] in
                    let relative = String(tail[tail.index(after: slash)...])
                    if self?.servePublishedMarkcutMarkdown(relativePath: relative, root: mount,
                                                            headers: immutableFileHeaders,
                                                            headOnly: method == "HEAD", connection: connection, publicIsolation:isolatedPublicFile) == true {
                        return
                    }
                    self?.serveStaticFile(relativePath: relative,
                                          root: mount, rangeHeader: immutableRangeHeader,
                                          headOnly: method == "HEAD", connection: connection, publicIsolation:isolatedPublicFile)
                }
            } else if ["GET", "HEAD"].contains(method),
               path.hasPrefix("/files/") || path.hasPrefix("/public/"),
               let root = _staticFileRoot {
                let prefix = path.hasPrefix("/files/") ? "/files/" : "/public/"
                let relativePath = String(path.dropFirst(prefix.count))
                serveRustOrSwift(method: method, path: path, requestHeaders: immutableFileHeaders,
                                 connection: connection, publicIsolation:isolatedPublicFile) { [weak self] in
                    self?.serveStaticFile(relativePath: relativePath, root: root,
                                          rangeHeader: immutableRangeHeader,
                                          headOnly: method == "HEAD", connection: connection, publicIsolation:isolatedPublicFile)
                }
            } else {
                sendHTTP(connection: connection, status: 404, body: "Not found".data(using: .utf8),extraHeaders:fileIsolationHeaders)
            }
        }
    }

    /// Extract URL-only REST credentials and optional tool name.
    nonisolated static func restRoute(_ path: String) -> (token: String, tool: String?)? {
        guard path.hasPrefix("/mcp/rest/") else { return nil }
        let components = path.dropFirst("/mcp/rest/".count)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(components.count),
              let token = String(components[0]).removingPercentEncoding,
              !token.isEmpty else { return nil }
        if components.count == 1 { return (token, nil) }
        guard let tool = String(components[1]).removingPercentEncoding,
              !tool.isEmpty else { return nil }
        return (token, tool)
    }

    /// The private delivery acquisition tool is not a generic OAuth agent tool.
    /// It can only be used locally or by the user's Master Access Code.
    nonisolated static func requiresMasterCode(_ name: String) -> Bool {
        name == "review.preview.acquire" || name.hasSuffix(".review.preview.acquire")
    }

    nonisolated private static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        let value = String(describing: endpoint).lowercased()
        return value.contains("127.0.0.1") || value.contains("::1") || value.contains("localhost")
    }

    // MARK: - MCP JSON-RPC Handler (nonisolated)

    nonisolated private func handleMCPPostNonisolated(
        body: Data?, connection: NWConnection, isLocal: Bool, authorized: Bool,
        masterAuthorized: Bool, mobileBearer: String? = nil, principal: String?
    ) {
        guard let body,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            sendJSONRPCError(connection: connection, id: nil, code: -32700, message: "Parse error")
            return
        }

        let id = json["id"]
        let method = json["method"] as? String
        let params = json["params"] as? [String: Any] ?? [:]
        let modern = Self.isModernRequest(params)

        guard id != nil else {
            sendHTTP(connection: connection, status: 202, body: nil)
            return
        }

        guard let method else {
            sendJSONRPCError(connection: connection, id: id, code: -32600, message: "Missing method")
            return
        }

        switch method {
        case "server/discover":
            let result: [String: Any] = [
                "resultType": "complete",
                "supportedVersions": Self.supportedProtocolVersions,
                "capabilities": Self.jsonValueToAny(Self.advertisedCapabilities),
                "instructions": "Neo exposes the native and configured Core capabilities enabled for remote access.",
                "ttlMs": 3_600_000,
                "cacheScope": "private",
                "_meta": ["io.modelcontextprotocol/serverInfo": Self.serverInfo(name: _snapshotName, version: _snapshotVersion)],
            ]
            sendJSONRPCResult(connection: connection, id: id, result: result)

        case "initialize":
            let requested = params["protocolVersion"] as? String
            let selected = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil } ?? "2025-03-26"
            let result: [String: Any] = [
                "protocolVersion": selected,
                "capabilities": Self.jsonValueToAny(Self.advertisedCapabilities),
                "serverInfo": ["name": _snapshotName, "version": _snapshotVersion]
            ]
            sendJSONRPCResult(connection: connection, id: id, result: result)

        case "resources/list":
            let visibleResources: [[String: Any]]
            if isLocal {
                visibleResources = _snapshotResources
            } else if authorized {
                visibleResources = _snapshotResources.filter { resource in
                    guard let uri = resource["uri"] as? String else { return false }
                    return Self.remoteResourceAllowed(uri: uri,
                                                      explicitURIs: _snapshotRemoteAllowedResourceURIs,
                                                      providers: _snapshotRemoteAllowedProviders)
                }
            } else {
                visibleResources = []
            }
            sendJSONRPCResult(connection: connection, id: id, result: ["resources": visibleResources], modern: modern)

        case "resources/read":
            guard let uri = params["uri"] as? String, !uri.isEmpty else {
                sendJSONRPCError(connection: connection, id: id, code: -32602, message: "Missing resource uri")
                return
            }
            if !isLocal {
                guard authorized else {
                    sendJSONRPCError(connection: connection, id: id, code: -32001, message: "Remote MCP requires a valid Neo token")
                    return
                }
                guard Self.remoteResourceAllowed(uri: uri,
                                                 explicitURIs: _snapshotRemoteAllowedResourceURIs,
                                                 providers: _snapshotRemoteAllowedProviders) else {
                    sendJSONRPCError(connection: connection, id: id, code: -32003, message: "MCP resource is not enabled for remote access")
                    return
                }
            }
            guard let handler = _snapshotResourceHandlers[uri] else {
                sendJSONRPCError(connection: connection, id: id, code: -32002, message: "Unknown resource: \(uri)")
                return
            }
            Task.detached { [weak self] in
                do {
                    let encoded = try await handler(uri)
                    guard encoded.hasPrefix("mcpresult:"),
                          let data = Data(base64Encoded: String(encoded.dropFirst("mcpresult:".count))),
                          let forwarded = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw NeoYRuntimeControlError.federation("federated resource result is invalid")
                    }
                    self?.sendJSONRPCResult(connection: connection, id: id, result: forwarded, modern: modern)
                } catch {
                    self?.sendJSONRPCError(connection: connection, id: id, code: -32002, message: error.localizedDescription)
                }
            }

        case "tools/list":
            let visibleTools: [[String: Any]]
            if isLocal {
                visibleTools = _snapshotTools.filter { tool in
                    guard let name = tool["name"] as? String else { return false }
                    return !_snapshotDisabledFeatureTools.contains(name)
                }
            } else if authorized {
                visibleTools = _snapshotTools.filter {
                    guard let name = $0["name"] as? String else { return false }
                    guard !_snapshotDisabledFeatureTools.contains(name) else { return false }
                    guard masterAuthorized || !Self.requiresMasterCode(name) else { return false }
                    return Self.remoteToolAllowed(name, tools: _snapshotRemoteAllowedTools,
                        providers: _snapshotRemoteAllowedProviders, ownership: _snapshotFederatedToolProviders)
                }.map(Self.normalizeRemoteTool)
            } else {
                visibleTools = []
            }
            sendJSONRPCResult(connection: connection, id: id, result: ["tools": visibleTools], modern: modern)

        case "tools/call":
            guard let toolName = params["name"] as? String else {
                let provenance = ToolCallAudit.Provenance(origin: isLocal ? .local : .remote, provider: nil)
                toolCallAudit.record(
                    callID: UUID(),
                    toolName: "<unknown>",
                    provenance: provenance,
                    status: .denied,
                    errorCode: .invalidRequest
                )
                sendJSONRPCError(connection: connection, id: id, code: -32602, message: "Missing tool name")
                return
            }
            let callID = UUID()
            let provider = _snapshotFederatedToolProviders[toolName] ?? Self.remoteProvider(
                forToolName: toolName,
                ownership: _snapshotFederatedToolProviders
            )
            let provenance = ToolCallAudit.Provenance(
                origin: isLocal ? .local : .remote,
                provider: provider
            )
            let reviewDevice = (params["arguments"] as? [String: Any])?["deviceId"] as? String
            let mobileReviewAuthorized = Self.requiresMasterCode(toolName) &&
                _snapshotOAuthService?.isRegisteredMobileBearer(mobileBearer, deviceID: reviewDevice) == true
            if !isLocal && Self.requiresMasterCode(toolName) && !masterAuthorized && !mobileReviewAuthorized {
                toolCallAudit.record(callID: callID, toolName: toolName,
                    provenance: provenance, status: .denied, errorCode: .authorizationDenied)
                sendJSONRPCError(connection: connection, id: id, code: -32003,
                    message: "Review acquisition requires an authorized Neo Mobile device or Master Access Code")
                return
            }
            if _snapshotDisabledFeatureTools.contains(toolName) {
                toolCallAudit.record(
                    callID: callID, toolName: toolName, provenance: provenance,
                    status: .denied, errorCode: .authorizationDenied
                )
                sendJSONRPCError(connection: connection, id: id, code: -32003,
                    message: "Feature '\(toolName)' is disabled")
                return
            }
            if !isLocal {
                guard authorized else {
                    toolCallAudit.record(
                        callID: callID,
                        toolName: toolName,
                        provenance: provenance,
                        status: .denied,
                        errorCode: .authorizationDenied
                    )
                    sendJSONRPCError(connection: connection, id: id, code: -32001,
                        message: "Remote MCP requires a valid Neo token")
                    return
                }
                guard Self.remoteToolAllowed(toolName, tools: _snapshotRemoteAllowedTools,
                    providers: _snapshotRemoteAllowedProviders, ownership: _snapshotFederatedToolProviders) else {
                    toolCallAudit.record(
                        callID: callID,
                        toolName: toolName,
                        provenance: provenance,
                        status: .denied,
                        errorCode: .authorizationDenied
                    )
                    sendJSONRPCError(connection: connection, id: id, code: -32003,
                        message: "Tool '\(toolName)' is not enabled for remote access")
                    return
                }
            }
            guard let handler = _snapshotHandlers[toolName] else {
                toolCallAudit.record(
                    callID: callID,
                    toolName: toolName,
                    provenance: provenance,
                    status: .notFound,
                    errorCode: .unknownTool
                )
                sendJSONRPCError(connection: connection, id: id, code: -32602,
                    message: "Tool '\(toolName)' not found. Available: \(_snapshotToolNames.joined(separator: ", "))")
                return
            }

            // Only authenticated, enabled, existing tools may trigger Skill setup.
            let descriptor = _snapshotTools.first { ($0["name"] as? String) == toolName } ?? [:]
            let missingSkills = NeoCLISetup.missingSkillsOnDisk(
                forTool: toolName, advertised: NeoCLISetup.advertisedSkills(from: descriptor))
            if !missingSkills.isEmpty {
                let required = NeoCLISetup.requiredSkills(
                    forTool: toolName, advertised: NeoCLISetup.advertisedSkills(from: descriptor))
                let unapproved = missingSkills.subtracting(NeoCLISetup.managedSkillSources.keys)
                if unapproved.isEmpty {
                    Task.detached(priority: .utility) {
                        do { _ = try NeoCLISetup.ensureToolSkills(required) }
                        catch { NSLog("Neo MCP required Skill setup failed: %@", error.localizedDescription) }
                    }
                }
                toolCallAudit.record(
                    callID: callID, toolName: toolName, provenance: provenance,
                    status: .denied, errorCode: .authorizationDenied
                )
                sendJSONRPCError(connection: connection, id: id, code: -32003,
                    message: unapproved.isEmpty
                        ? "Neo is setting up required Skills: \(missingSkills.sorted().joined(separator: ", ")). Retry after setup."
                        : "Required Skills have no approved source: \(unapproved.sorted().joined(separator: ", ")). Configure an approved source before enabling this tool.")
                return
            }

            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let jsonArgs = Self.toJSONValue(arguments)
            let startedAt = Date()
            // Core typed content can carry private files. Log the call lifecycle, not media or paths.
            let metadataOnly = toolName == "content"
            toolCallAudit.record(
                callID: callID,
                toolName: toolName,
                provenance: provenance,
                status: .started,
                input: metadataOnly ? nil : jsonArgs
            )
            if let onToolCall {
                let argsPreview: String
                if metadataOnly {
                    argsPreview = ""
                } else if let data = try? JSONSerialization.data(withJSONObject: Self.jsonValueToAny(jsonArgs), options: [.sortedKeys]) {
                    argsPreview = String(data: data, encoding: .utf8) ?? ""
                } else { argsPreview = "" }
                onToolCall(callID, toolName, argsPreview)
            }

            // Tool handlers may need MainActor — run in a detached task
            Task.detached { [weak self] in
                defer { self?.onToolCallFinished?(callID) }
                do {
                    let result = try await AskQuestions.$requestPrincipal.withValue(principal) { try await handler(jsonArgs) }
                    func recordTerminal(status: ToolCallAudit.Status, code: ToolCallAudit.ErrorCode, output: JSONValue) {
                        self?.toolCallAudit.record(
                            callID: callID,
                            toolName: toolName,
                            provenance: provenance,
                            status: status,
                            errorCode: code,
                            output: metadataOnly ? nil : output,
                            startedAt: startedAt
                        )
                    }
                    // Image results come back as "b64:<mime>,<base64>"; everything else is text.
                    // (Never infer from length/newlines — a long single-line JSON result is text.)
                    if result.hasPrefix("mcpresult:"),
                       let data = Data(base64Encoded: String(result.dropFirst("mcpresult:".count))),
                       let forwarded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let forwardedFailed = (forwarded["isError"] as? Bool) == true
                        recordTerminal(
                            status: forwardedFailed ? .failed : .succeeded,
                            code: forwardedFailed ? .forwardedToolError : .none,
                            output: Self.toJSONValue(forwarded)
                        )
                        self?.sendJSONRPCResult(connection: connection, id: id, result: forwarded, modern: modern)
                        return
                    }
                    let content: [[String: Any]]
                    if result.hasPrefix("b64:"), let comma = result.firstIndex(of: ",") {
                        let mime = String(result[result.index(result.startIndex, offsetBy: 4)..<comma])
                        let payload = String(result[result.index(after: comma)...])
                        content = [["type": "image", "data": payload, "mimeType": mime.isEmpty ? "image/png" : mime]]
                    } else {
                        content = [["type": "text", "text": result]]
                    }
                    recordTerminal(status: .succeeded, code: .none, output: Self.toJSONValue(["content": content, "isError": false]))
                    self?.sendJSONRPCResult(connection: connection, id: id, result: [
                        "content": content, "isError": false
                    ], modern: modern)
                } catch {
                    self?.toolCallAudit.record(
                        callID: callID,
                        toolName: toolName,
                        provenance: provenance,
                        status: .failed,
                        errorCode: .handlerError,
                        underlyingError: metadataOnly ? nil : error,
                        output: metadataOnly ? nil : Self.toJSONValue(["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true]),
                        startedAt: startedAt
                    )
                    self?.sendJSONRPCResult(connection: connection, id: id, result: [
                        "content": [["type": "text", "text": "Error: \(error.localizedDescription)"]],
                        "isError": true
                    ], modern: modern)
                }
            }

        case "ping":
            sendJSONRPCResult(connection: connection, id: id, result: [:] as [String: Any], modern: modern)

        default:
            sendJSONRPCError(connection: connection, id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    nonisolated static func normalizeRemoteTool(_ tool: [String: Any]) -> [String: Any] {
        var value = tool
        let name = tool["name"] as? String ?? "tool"
        value["title"] = tool["title"] ?? name
            .split(whereSeparator: { ".-_".contains($0) })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
        value["inputSchema"] = normalizeSchema(tool["inputSchema"] ?? ["type": "object", "properties": [:]])
        var annotations: [String: Any] = [
            "readOnlyHint": false,
            "destructiveHint": false,
            "idempotentHint": false,
            "openWorldHint": false,
        ]
        for (key, item) in tool["annotations"] as? [String: Any] ?? [:] { annotations[key] = item }
        let schemes: [[String: Any]] = [["type": "oauth2", "scopes": ["mcp"]]]
        value["annotations"] = annotations
        value["securitySchemes"] = schemes
        var metadata = tool["_meta"] as? [String: Any] ?? [:]
        metadata["securitySchemes"] = schemes
        value["_meta"] = metadata
        return value
    }

    nonisolated private static func normalizeSchema(_ raw: Any) -> Any {
        if let array = raw as? [Any] { return array.map(normalizeSchema) }
        guard let object = raw as? [String: Any] else { return raw }
        let numericKeywords: Set<String> = [
            "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf",
            "minLength", "maxLength", "minItems", "maxItems", "minProperties", "maxProperties",
        ]
        var result: [String: Any] = [:]
        for (key, item) in object {
            let normalized = normalizeSchema(item)
            if numericKeywords.contains(key), let boolean = normalized as? Bool {
                result[key] = boolean ? 1 : 0
            } else if key == "const", let boolean = normalized as? Bool,
                      ["integer", "number"].contains(object["type"] as? String ?? "") {
                result[key] = boolean ? 1 : 0
            } else {
                result[key] = normalized
            }
        }
        return result
    }

    nonisolated private static func isModernRequest(_ params: [String: Any]) -> Bool {
        guard let metadata = params["_meta"] as? [String: Any] else { return false }
        return metadata["io.modelcontextprotocol/protocolVersion"] as? String == modernProtocolVersion
    }

    nonisolated private static func serverInfo(name: String, version: String) -> [String: Any] {
        ["name": name, "title": "neo", "version": version,
         "description": "Privileged Neo runtime for the host Mac."]
    }

    nonisolated private static func completeModern(_ result: [String: Any], name: String,
                                                   version: String) -> [String: Any] {
        var value = result
        value["resultType"] = value["resultType"] ?? "complete"
        var metadata = value["_meta"] as? [String: Any] ?? [:]
        metadata["io.modelcontextprotocol/serverInfo"] = serverInfo(name: name, version: version)
        value["_meta"] = metadata
        return value
    }

    // MARK: - HTTP Response Helpers (nonisolated for httpQueue access)

    nonisolated private func sendJSONRPCResult(connection: NWConnection, id: Any?, result: [String: Any],
                                               modern: Bool = false) {
        var response: [String: Any] = [
            "jsonrpc": "2.0",
            "result": modern ? Self.completeModern(result, name: _snapshotName, version: _snapshotVersion) : result
        ]
        if let id { response["id"] = id }
        sendJSON(connection: connection, status: 200, json: response)
    }

    nonisolated private func sendJSONRPCError(connection: NWConnection, id: Any?, code: Int, message: String) {
        var response: [String: Any] = [
            "jsonrpc": "2.0",
            "error": ["code": code, "message": message]
        ]
        if let id { response["id"] = id }
        sendJSON(connection: connection, status: 200, json: response)
    }

    nonisolated private func sendJSON(connection: NWConnection, status: Int, json: [String: Any]) {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]) else {
            connection.cancel()
            return
        }
        sendHTTP(connection: connection, status: status, body: jsonData, contentType: "application/json")
    }

    nonisolated private static func fetchMobileJobHistory(job: String, repository: String) async -> (status: Int, body: Data?) {
        func get(_ path: String, query: [URLQueryItem]) async -> (Int, Data?) {
            var components = URLComponents(string: "http://127.0.0.1:8787\(path)")!
            components.queryItems = query
            guard let url = components.url else { return (502, nil) }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                return ((response as? HTTPURLResponse)?.statusCode ?? 502, data)
            } catch { return (502, nil) }
        }
        let preflight = await get("/api/job", query: [URLQueryItem(name: "id", value: job)])
        guard preflight.0 == 200 else { return (preflight.0 == 404 ? 409 : 502, nil) }
        guard let preflightData = preflight.1,
              let found = try? JSONSerialization.jsonObject(with: preflightData) as? [String: Any] else { return (502, nil) }
        guard UnifiedGatewayMobileHistory.matchesJob(found, job: job, repository: repository) else { return (409, nil) }
        let response = await get("/api/events", query: [URLQueryItem(name: "job", value: job), URLQueryItem(name: "limit", value: "60")])
        guard response.0 == 200, let data = response.1,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let projected = UnifiedGatewayMobileHistory.project(rows, job: job),
              let output = try? JSONSerialization.data(withJSONObject: projected, options: [.sortedKeys]) else {
            return (502, nil)
        }
        return (200, output)
    }

    nonisolated private func sendHTTP(connection: NWConnection, status: Int, body: Data?,
                          contentType: String = "application/json",
                          extraHeaders: [String: String] = [:]) {
        let statusText: String
        switch status {
        case 200: statusText = "OK"
        case 202: statusText = "Accepted"
        case 204: statusText = "No Content"
        case 302: statusText = "Found"
        case 303: statusText = "See Other"
        case 400: statusText = "Bad Request"
        case 401: statusText = "Unauthorized"
        case 404: statusText = "Not Found"
        case 409: statusText = "Conflict"
        case 413: statusText = "Content Too Large"
        case 415: statusText = "Unsupported Media Type"
        case 422: statusText = "Unprocessable Content"
        case 403: statusText = "Forbidden"
        case 405: statusText = "Method Not Allowed"
        case 500: statusText = "Internal Server Error"
        case 502: statusText = "Bad Gateway"
        case 503: statusText = "Service Unavailable"
        default: statusText = "Unknown"
        }

        var headers = [
            "HTTP/1.1 \(status) \(statusText)",
            "Connection: close"
        ]

        if let body, !body.isEmpty {
            headers.append("Content-Type: \(contentType)")
            headers.append("Content-Length: \(body.count)")
        }

        for (key, value) in extraHeaders {
            headers.append("\(key): \(value)")
        }

        headers.append("")
        headers.append("")

        var responseData = Data(headers.joined(separator: "\r\n").utf8)
        if let body { responseData.append(body) }

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - MCP Tool Schema Builder

    private func buildMCPSchema(_ tool: ToolDefinition) -> [String: Any] {
        var schema: [String: Any] = ["name": tool.name]
        if let desc = tool.description { schema["description"] = desc }

        if let params = tool.parameters, case .object = params {
            schema["inputSchema"] = jsonValueToAny(params)
        } else {
            schema["inputSchema"] = [
                "type": "object",
                "properties": [:] as [String: Any]
            ]
        }

        return schema
    }

    // MARK: - JSON Conversion

    /// Convert Foundation types to `JSONValue`.
    nonisolated public static func toJSONValue(_ value: Any) -> JSONValue {
        switch value {
        case let str as String:
            return .string(str)
        case let num as NSNumber:
            if CFBooleanGetTypeID() == CFGetTypeID(num) {
                return .bool(num.boolValue)
            }
            if num.doubleValue == Double(num.intValue) {
                return .int(num.intValue)
            }
            return .double(num.doubleValue)
        case let dict as [String: Any]:
            return .object(dict.mapValues { toJSONValue($0) })
        case let arr as [Any]:
            return .array(arr.map { toJSONValue($0) })
        case is NSNull:
            return .null
        default:
            return .string(String(describing: value))
        }
    }

    /// Convert `JSONValue` to Foundation types for JSON serialization.
    nonisolated public static func jsonValueToAny(_ value: JSONValue) -> Any {
        switch value {
        case .string(let s): return s
        case .int(let i): return i
        case .double(let d): return d
        case .bool(let b): return b
        case .null: return NSNull()
        case .object(let dict): return dict.mapValues { jsonValueToAny($0) }
        case .array(let arr): return arr.map { jsonValueToAny($0) }
        }
    }

    // Private instance version for internal use
    private func jsonValueToAny(_ value: JSONValue) -> Any {
        Self.jsonValueToAny(value)
    }

    private func log(_ message: String) {
        onLog?(message)
    }

    // MARK: - Static File Serving

    /// Delegate only file content over private loopback; preserve the exact
    /// existing Swift fallback, URL surface and mount policy on failure.
    nonisolated private func serveRustOrSwift(method: String, path: String,
                                              requestHeaders: [String: String], connection: NWConnection,
                                              publicIsolation: Bool = false,
                                              fallback: @escaping @Sendable () -> Void) {
        guard let sidecar = _rustFileSidecar,
              sidecar.forward(method: method, path: path, requestHeaders: requestHeaders,
                              client: connection, queue: httpQueue, publicIsolation:publicIsolation, fallback: fallback) else {
            fallback()
            return
        }
    }

    // Rust sidecar is primary. On sidecar failure, provide the same
    // representation selection for already-published Markcut Markdown.
    // No compilation or source rewrite occurs on an HTTP read.
    nonisolated private func servePublishedMarkcutMarkdown(
        relativePath: String, root: URL, headers: [String: String],
        headOnly: Bool, connection: NWConnection, personalShare: Bool = false, publicIsolation:Bool = false
    ) -> Bool {
        guard relativePath.lowercased().hasSuffix(".md"),
              !relativePath.contains("\\"),
              headers["range"] == nil,
              let accept = headers["accept"],
              accept.split(separator: ",").contains(where: {
                  $0.trimmingCharacters(in: .whitespaces).hasPrefix("text/html")
              }),
              !accept.contains("text/markdown") else { return false }
        if let destination = headers["sec-fetch-dest"],
           destination != "document" && destination != "iframe" {
            return false
        }
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let source = root.appendingPathComponent(relativePath).resolvingSymlinksInPath().standardizedFileURL
        guard source.path.hasPrefix(base + "/"),
              FileManager.default.fileExists(atPath: source.path),
              let markcut = (fixtureFileMounts ?? NeoYFileMounts.load())["markcut"] else { return false }
        let key = SHA256.hash(data: Data(source.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let compiled = markcut.appendingPathComponent("revisions/\(key).browser.json")
        let page = markcut.appendingPathComponent("player/browser.html")
        guard FileManager.default.fileExists(atPath: compiled.path),
              let size = (try? FileManager.default.attributesOfItem(atPath: page.path))?[.size] as? NSNumber,
              size.intValue > 0 && size.intValue <= 12 * 1024,
              let template = try? String(contentsOf: page, encoding: .utf8) else { return false }
        let sentinel = String(repeating: "f", count: 64)
        guard template.components(separatedBy: sentinel).count == 2 else { return false }
        let html = Data(template.replacingOccurrences(of: sentinel, with: key).utf8)
        var extra = [
            "Cache-Control": "no-store, max-age=0",
            "Vary": "Accept, Sec-Fetch-Dest",
            "X-Content-Type-Options": "nosniff",
            "Access-Control-Allow-Origin": "*"
        ]
        if personalShare {
            extra["Content-Security-Policy"] = "sandbox allow-scripts; worker-src 'none'; frame-ancestors 'none'; base-uri 'none'"
            extra["Referrer-Policy"] = "no-referrer"
        }
        if publicIsolation {extra.merge(NeoPublicFileIsolation.headers){_,v in v}}
        if headOnly {
            extra["Content-Type"] = "text/html; charset=utf-8"
            extra["Content-Length"] = String(html.count)
        }
        sendHTTP(connection: connection, status: 200, body: headOnly ? nil : html,
                 contentType: "text/html; charset=utf-8", extraHeaders: extra)
        return true
    }

    nonisolated private func serveStaticFile(
        relativePath: String,
        root: URL,
        rangeHeader: String?,
        headOnly: Bool,
        connection: NWConnection,
        personalFile: NeoPersonalBrowser.Files? = nil, renewalCookie: String? = nil, publicIsolation:Bool = false,
        mimeOverride: String? = nil
    ) {
        let isolation = publicIsolation ? NeoPublicFileIsolation.headers : [:]
        // Never expose hidden project metadata, credentials, or traversal segments.
        let segments = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." || $0.hasPrefix(".") }),
              !relativePath.contains("\\") else {
            sendHTTP(connection: connection, status: 403, body: Data("Forbidden".utf8),extraHeaders:isolation)
            return
        }
        // Security: prevent path traversal
        let fileURL = root.appendingPathComponent(relativePath).resolvingSymlinksInPath()

        // Verify the resolved path is still under root
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPath = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard fileURL.standardizedFileURL.path.hasPrefix(rootPath) else {
            sendHTTP(connection: connection, status: 403, body: "Forbidden".data(using: .utf8),extraHeaders:isolation)
            return
        }

        guard FileManager.default.fileExists(atPath: fileURL.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let fileSize = (attrs[.size] as? NSNumber)?.uint64Value,
              attrs[.type] as? FileAttributeType == .typeRegular else {
            sendHTTP(connection: connection, status: 404, body: "Not found".data(using: .utf8),extraHeaders:isolation)
            return
        }

        guard fileSize > 0 else { sendHTTP(connection: connection, status: 200, body: Data(),extraHeaders:isolation); return }
        let mime = mimeOverride ?? Self.mime(forExtension: fileURL.pathExtension.lowercased())

        // Parse Range: bytes=a-b | bytes=a- | bytes=-suffix
        var start: UInt64 = 0
        var end: UInt64 = fileSize - 1
        var isRange = false
        if let rangeHeader, rangeHeader.hasPrefix("bytes=") {
            let spec = rangeHeader.dropFirst("bytes=".count)
            let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let head = parts.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let tail = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            if let s = UInt64(head) {
                start = min(s, fileSize - 1)
                if let e = UInt64(tail) { end = min(e, fileSize - 1) }
                isRange = true
            } else if head.isEmpty, let suffix = UInt64(tail) {
                start = fileSize > suffix ? fileSize - suffix : 0
                isRange = true
            }
        }
        if end < start { end = start }
        let contentLength = end - start + 1

        var headers: [String]
        if isRange {
            headers = [
                "HTTP/1.1 206 Partial Content",
                "Content-Type: \(mime)",
                "Content-Range: bytes \(start)-\(end)/\(fileSize)",
                "Content-Length: \(contentLength)",
                "Accept-Ranges: bytes",
                "Access-Control-Allow-Origin: *",
                "Cross-Origin-Resource-Policy: cross-origin",
                "X-Content-Type-Options: nosniff",
                "Connection: close"
            ]
        } else {
            headers = [
                "HTTP/1.1 200 OK",
                "Content-Type: \(mime)",
                "Content-Length: \(contentLength)",
                "Accept-Ranges: bytes",
                "Access-Control-Allow-Origin: *",
                "Cross-Origin-Resource-Policy: cross-origin",
                "X-Content-Type-Options: nosniff",
                "Connection: close"
            ]
        }

        if mime.lowercased().hasPrefix("text/markdown") {
            headers.append("Cache-Control: no-store, max-age=0")
            headers.append("Vary: Accept, Sec-Fetch-Dest")
        }
        if let mode = personalFile {
            headers.append("Content-Security-Policy: sandbox allow-scripts; worker-src 'none'; frame-ancestors 'none'; base-uri 'none'")
            headers.append("Service-Worker-Allowed: /files/no-service-worker/")
            headers.append("Referrer-Policy: no-referrer")
            if mode == .ownerDownload {
                headers.removeAll { $0.hasPrefix("Access-Control-Allow-Origin") || $0.hasPrefix("Cross-Origin-Resource-Policy") }
                headers.append("Cache-Control: no-store")
                headers.append("Content-Disposition: attachment")
                if let renewalCookie { headers.append("Set-Cookie: \(renewalCookie)") }
            }
        }
        headers += isolation.map{"\($0.key): \($0.value)"}
        let headerData = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        if headOnly {
            connection.send(content: headerData, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }

        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            sendHTTP(connection: connection, status: 500, body: "Read error".data(using: .utf8),extraHeaders:isolation)
            return
        }
        if start > 0 { try? handle.seek(toOffset: start) }

        connection.send(content: headerData, completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            Self.streamFileChunks(connection: connection, handle: handle, remaining: contentLength)
        })
    }

    /// Stream file contents in 1MB chunks — memory stays bounded for multi-GB videos.
    nonisolated private static func streamFileChunks(connection: NWConnection, handle: FileHandle, remaining: UInt64) {
        guard remaining > 0 else {
            try? handle.close()
            connection.cancel()
            return
        }
        let size = min(Int(remaining), 1 << 20)
        guard let chunk = try? handle.read(upToCount: size), !chunk.isEmpty else {
            try? handle.close()
            connection.cancel()
            return
        }
        let sent = UInt64(chunk.count)
        connection.send(content: chunk, completion: .contentProcessed { error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            streamFileChunks(connection: connection, handle: handle, remaining: remaining - sent)
        })
    }

    nonisolated private static func mime(forExtension ext: String) -> String {
        switch ext {
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        case "json": return "application/json"
        case "md": return "text/markdown; charset=utf-8"
        case "py": return "text/plain; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "srt": return "text/plain"
        case "html", "htm": return "text/html"
        case "js": return "application/javascript"
        case "css": return "text/css"
        default: return "application/octet-stream"
        }
    }
}
