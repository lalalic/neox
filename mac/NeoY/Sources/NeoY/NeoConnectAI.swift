import Foundation

/// Native entrypoint for the one-time, local WebChat connection workflow.
enum NeoConnectAI {
    static let requiredRemoteTools: Set<String> = ["status", "shell", "fs"]

    static func run() async throws -> String {
        _ = try NeoCLISetup.installIfMissing()
        guard NeoCLISetup.cliPath() != nil else {
            throw failure("Neo CLI is not ready. Complete local setup first.")
        }
        _ = try NeoCLISetup.ensureToolSkills(["webhelm"])
        guard let resource = Bundle.main.url(forResource: "neo-connect-ai", withExtension: "mjs")
            ?? Bundle.main.url(forResource: "neo-connect-ai", withExtension: "mjs", subdirectory: "Scripts") else {
            throw failure("Missing bundled Connect AI workflow.")
        }
        // The user approves remote access through the native Setup window.
        // Wait for the existing tunnel to publish its public HTTPS address.
        var endpoint: String?
        for _ in 0..<120 {
            let settings = NeoYDeploymentSettingsStore.load()
            guard settings.tunnelMode != .off,
                  requiredRemoteTools.isSubset(of: settings.enabledRemoteTools) else {
                throw failure("Required Remote MCP access is not approved.")
            }
            if let address = settings.publicMCPURL,
               let url = URL(string: address), url.scheme == "https",
               url.path == "/mcp", url.user == nil, url.password == nil,
               url.query == nil, url.fragment == nil {
                endpoint = address
                break
            }
            try await NeoYSleep.sleep(for: .seconds(1))
        }
        guard let endpoint else {
            throw failure("Remote MCP is not ready. Check the existing tunnel in Setup.")
        }
        // A recorded URL does not prove that the tunnel routes to *this* Neo.
        // Validate the OAuth discovery document before modifying any AI account.
        var verificationError: Error = failure("Public MCP endpoint is not reachable")
        var verified = false
        for attempt in 0..<20 {
            do {
                try await verifyPublicMCP(endpoint)
                verified = true
                break
            } catch {
                verificationError = error
                if attempt < 19 { try await NeoYSleep.sleep(for: .seconds(3)) }
            }
        }
        guard verified else { throw verificationError }
        let env = ProcessInfo.processInfo.environment.merging([
            "PATH": "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        ]) { _, configured in configured }
        let output = try NeoCLISetup.runCLI(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["node", resource.path, endpoint, ToolCallAudit.defaultURL.path, NeoYDeploymentSettingsStore.load().configuredAIConnectorName],
            environment: env
        )
        guard output.status == 0,
              let data = output.stdout.data(using: .utf8),
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              receipt["status"] as? String == "verified",
              let platform = receipt["platform"] as? String else {
            throw failure(output.stderr.isEmpty ? "Neo connection was not verified." : String(output.stderr.prefix(300)))
        }
        return "Neo connection verified: \(platform)."
    }

    /// The protected-resource metadata must advertise exactly the user-specific
    /// endpoint; accepting an arbitrary 200 response could connect to the owner.
    static func verifyPublicMCP(_ endpoint: String) async throws {
        guard let url = URL(string: endpoint), url.scheme == "https",
              url.path == "/mcp", url.port == nil, let hostname = url.host else {
            throw failure("Invalid public MCP endpoint")
        }
        var request = URLRequest(url: URL(string: "https://\(hostname)/.well-known/oauth-protected-resource/mcp")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              metadata["resource"] as? String == endpoint,
              let issuers = metadata["authorization_servers"] as? [String],
              issuers.contains("https://\(hostname)") else {
            throw failure("Tunnel OAuth metadata does not match this Neo MCP address. Check Cloudflare routing and Neo Remote MCP settings.")
        }
        // OAuth discovery alone is insufficient: the HTTP MCP endpoint must
        // also be up and require authentication (no tools exposed anonymously).
        var mcpRequest = URLRequest(url: url)
        mcpRequest.httpMethod = "POST"
        mcpRequest.httpBody = #"{"jsonrpc":"2.0","id":"neo-public-auth-probe","method":"tools/list","params":{}}"#.data(using: .utf8)
        mcpRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        mcpRequest.cachePolicy = .reloadIgnoringLocalCacheData
        mcpRequest.timeoutInterval = 8
        let (_, mcpResponse) = try await URLSession.shared.data(for: mcpRequest)
        guard (mcpResponse as? HTTPURLResponse)?.statusCode == 401 else {
            throw failure("Remote MCP is not reachable or authentication is not enforced")
        }
    }


    private static func failure(_ message: String) -> NSError {
        NSError(domain: "NeoConnectAI", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
