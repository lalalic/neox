import Foundation

/// Native entrypoint for the one-time, local WebChat connection workflow.
enum NeoConnectAI {
    static let requiredRemoteTools: Set<String> = ["status", "shell", "fs"]

    /// Connection is the *last* setup step. Do not enable remote tools or
    /// navigate to an AI provider before Neo.app's automatic Skills and
    /// service lifecycle actually reports healthy native and browser services.
    static func waitUntilReady(for platform: NeoAIPlatform?) async throws {
        let requiredServices = Set(["events-bus/nats", "events-bus/history", "agents-relay/daemon"])
        let home = FileManager.default.homeDirectoryForCurrentUser
        let webhelm = home.appendingPathComponent(".local/bin/webhelm")
        let env = ProcessInfo.processInfo.environment.merging([
            "PATH": NeoCLISetup.nodeEnvironmentPath
        ]) { _, configured in configured }
        var lastIssue = "Neo.app required Skills are still being installed"
        for attempt in 0..<60 {
            do {
                guard NeoCLISetup.cliPath() != nil,
                      FileManager.default.isExecutableFile(atPath: webhelm.path) else {
                    throw failure("Rust Neo CLI or WebHelm is not installed yet")
                }
                let status = try NeoCLISetup.runCLI(executable: webhelm,
                    arguments: ["status"], environment: env)
                guard status.status == 0,
                      let raw = status.stdout.data(using: .utf8),
                      let document = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                      let daemon = document["daemon"] as? [String: Any],
                      daemon["running"] as? Bool == true,
                      let chrome = document["chrome_guard"] as? [String: Any],
                      chrome["status"] as? String == "healthy" else {
                    throw failure("WebHelm daemon or managed Chrome is not healthy")
                }
                let inventory = try NeoRequiredSkillServices.pm2Inventory()
                guard let encoded = inventory.data(using: .utf8),
                      let services = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]] else {
                    throw failure("Skill service inventory is not ready")
                }
                let online = Set(services.compactMap { item -> String? in
                    guard let name = item["name"] as? String,
                          let info = item["pm2_env"] as? [String: Any],
                          info["status"] as? String == "online" else { return nil }
                    return name
                })
                guard requiredServices.isSubset(of: online) else {
                    throw failure("Required NATS, History and Relay services are not all online")
                }
                if let platform {
                    let contract = try NeoCLISetup.runCLI(executable: webhelm,
                        arguments: ["platform", "profile", platform.id, "setup-neo"],
                        environment: env)
                    let status = try NeoCLISetup.runCLI(executable: webhelm,
                        arguments: ["platform", "profile", platform.id, "status-neo"],
                        environment: env)
                    guard contract.status == 0, status.status == 0,
                          let setupData = contract.stdout.data(using: .utf8),
                          let statusData = status.stdout.data(using: .utf8),
                          Self.supportsPilot(setupData, statusData, platform: platform.id) else {
                        throw NSError(domain: "NeoPilotContract", code: 1, userInfo: [NSLocalizedDescriptionKey: "The installed Official WebHelm Actions for \(platform.title) do not yet support Neo Pilot. Update the Action pack."])
                    }
                }
                return
            } catch {
                if (error as NSError).domain == "NeoPilotContract" { throw error }
                lastIssue = error.localizedDescription
            }
            if attempt < 59 { try await NeoYSleep.sleep(for: .seconds(2)) }
        }
        throw failure("Neo local setup did not become ready: \(lastIssue)")
    }

    struct Outcome {
        let message: String
        let needsAttention: Bool
    }

    static func run(platform: NeoAIPlatform? = nil) async throws -> Outcome {
        try await waitUntilReady(for: platform)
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
        let connectorName = NeoYDeploymentSettingsStore.load().configuredAIConnectorName
        // Rebind prior evidence to the current MCP identity before reading
        // connected statuses. A changed tunnel must invalidate stale checks.
        try NeoAIConnectionStore.rebind(to: endpoint, connectorName: connectorName)
        let available = try NeoAIPlatformCatalog.installed()
        let platforms: [[String: Any]] = available.map { item in
            ["id": item.id, "title": item.title,
             "connected": NeoAIConnectionStore.isVerified(item.id,
                endpoint: endpoint, connectorName: connectorName)]
        }
        let catalog = try JSONSerialization.data(withJSONObject: [
            "version": 1, "platforms": platforms
        ])
        // Temporary per-run 0600 handoff file. Only non-secret platform IDs,
        // labels and already-verified booleans are sent to the local browser
        // coordinator; never forward operator tokens, tunnel URLs or OAuth.
        let catalogFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-setup-catalog-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: catalogFile.path,
              contents: catalog, attributes: [.posixPermissions: 0o600]) else {
            throw failure("Could not prepare the platform catalog.")
        }
        defer { try? FileManager.default.removeItem(at: catalogFile) }
        let output = try NeoCLISetup.runCLI(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["node", resource.path, endpoint, connectorName,
                        platform?.id ?? "", catalogFile.path],
            environment: env
        )
        guard output.status == 0,
              let data = output.stdout.data(using: .utf8),
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let setupStatus = receipt["status"] as? String,
              ["ready", "failed", "probe_required", "unsupported"].contains(setupStatus),
              receipt["connector_name"] as? String == connectorName,
              let bootstrap = receipt["bootstrap"] as? String,
              ["configured", "unsupported", "waiting_user", "failed", "pending"].contains(bootstrap),
              let connectedPlatform = receipt["platform"] as? String,
              NeoAIPlatform.validID(connectedPlatform),
              platform == nil || connectedPlatform == platform?.id else {
            throw failure(output.stderr.isEmpty ? "Neo connection was not verified." : String(output.stderr.prefix(300)))
        }
        // A provider may finish OAuth after Quick Tunnel restarted or the
        // owner changed domains. Never bind yesterday's successful probe to a
        // different live URL or connector identity.
        let current = NeoYDeploymentSettingsStore.load()
        guard current.publicMCPURL == endpoint,
              current.configuredAIConnectorName == connectorName else {
            throw failure("Neo MCP URL changed during verification. Reconnect this provider using the new URL.")
        }
        let mcpReady = receipt["mcp_ready"] as? Bool == true
        guard setupStatus != "ready" || (mcpReady && ["configured", "unsupported"].contains(bootstrap)) else {
            throw failure("Official setup-neo returned an inconsistent readiness receipt.")
        }
        if mcpReady {
            try NeoAIConnectionStore.markVerified(connectedPlatform, endpoint: endpoint,
                connectorName: connectorName)
        }
        let detail = receipt["message"] as? String ?? ""
        if setupStatus == "ready" {
            return Outcome(message: "Neo connection verified: \(connectedPlatform). Orchestrator bootstrap: \(bootstrap).", needsAttention: false)
        }
        return Outcome(message: "Neo MCP: \(mcpReady ? "verified" : "not verified"). Orchestrator bootstrap: \(bootstrap). Setup: \(setupStatus). \(detail)", needsAttention: true)

    }

    static func supportsPilot(_ setupData: Data, _ statusData: Data, platform: String) -> Bool {
        guard let setup = try? JSONSerialization.jsonObject(with: setupData) as? [String: Any],
              let status = try? JSONSerialization.jsonObject(with: statusData) as? [String: Any],
              setup["platform"] as? String == platform, status["platform"] as? String == platform,
              setup["name"] as? String == "setup-neo", status["name"] as? String == "status-neo",
              setup["source"] as? String == "Official", status["source"] as? String == "Official",
              let setupFields = setup["fields"] as? [String: Any],
              setupFields["endpoint"] != nil, setupFields["connector_name"] != nil,
              let statusFields = status["fields"] as? [String: Any],
              Set(statusFields.keys) == ["connector_name"],
              let output = setup["output"] as? [String: Any],
              let required = output["required"] as? [String] else { return false }
        return Set(["status", "connector_name", "mcp_ready", "bootstrap"]).isSubset(of: Set(required))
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
