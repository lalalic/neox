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
            try Task.checkCancellation()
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
        var setupStage: String? = nil
    }

    // The preview is a managed WebHelm Session, not an unmanaged browser tab.
    // It carries no endpoint or credentials and cannot initiate provider setup.
    // Only the native preflight can hand it to the independent coordinator.
    private static func openSetupPreview(platform: NeoAIPlatform?) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fm = FileManager.default
        let state = home.appendingPathComponent(".neo/data/app/ai-setup-coordinator/active.json")
        let webhelm = home.appendingPathComponent(".local/bin/webhelm")
        // Reattach to a durable coordinator without acquiring a second tab.
        guard !fm.fileExists(atPath: state.path), fm.isExecutableFile(atPath: webhelm.path) else { return nil }
        let env = ProcessInfo.processInfo.environment.merging(["PATH": NeoCLISetup.nodeEnvironmentPath]) { _, configured in configured }
        var owned: String?
        do {
            guard var url = URLComponents(string: "https://neo.qili2.com/setup/") else { return nil }
            if let platform { url.queryItems = [URLQueryItem(name: "platform", value: platform.id)] }
            guard let address = url.url?.absoluteString else { return nil }
            let started = try NeoCLISetup.runCLI(executable: webhelm,
                arguments: ["session", "start", "--url", address], environment: env)
            guard started.status == 0,
                  let data = started.stdout.data(using: .utf8),
                  let receipt = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sid = receipt["session_id"] as? String, validSetupSessionID(sid) else { return nil }
            owned = sid
            let code = fm.temporaryDirectory.appendingPathComponent("neo-setup-preview-\(UUID().uuidString).mjs")
            let source = #"""
                await activate_tab();
                await wait_for_load();
                await js(`(()=>{if(location.origin!=='https://neo.qili2.com'||!['/setup','/setup/'].includes(location.pathname))return false;
                const el=document.getElementById('platform-loading');if(el){el.id='platform-preparing';el.textContent='Preparing Neo…';}return true;})()`);
                """#
            guard fm.createFile(atPath: code.path, contents: Data(source.utf8),
                                attributes: [.posixPermissions: 0o600]) else { throw failure("Cannot prepare setup preview.") }
            defer { try? fm.removeItem(at: code) }
            let activated = try NeoCLISetup.runCLI(executable: webhelm,
                arguments: ["session", "exec", sid, "--code-file", code.path], environment: env)
            guard activated.status == 0 else { throw failure("Cannot activate setup preview.") }
            return sid
        } catch {
            if let owned { releaseSetupPreview(owned) }
            // Fresh installs may not yet have a ready WebHelm. The existing
            // readiness path will open the selector once the runtime exists.
            return nil
        }
    }

    static func validSetupSessionID(_ id: String) -> Bool {
        id.range(of: "^[a-f0-9]{16}$", options: .regularExpression) != nil
    }

    private static func releaseSetupPreview(_ sid: String) {
        let webhelm = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/webhelm")
        let env = ProcessInfo.processInfo.environment.merging(["PATH": NeoCLISetup.nodeEnvironmentPath]) { _, configured in configured }
        _ = try? NeoCLISetup.runCLI(executable: webhelm, arguments: ["session", "stop", sid], environment: env)
    }

    private static func maintainSetupPreview(_ sid: String) -> Task<Void, Never> {
        Task.detached {
            let webhelm = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/webhelm")
            let env = ProcessInfo.processInfo.environment.merging(["PATH": NeoCLISetup.nodeEnvironmentPath]) { _, configured in configured }
            while !Task.isCancelled {
                do { try await NeoYSleep.sleep(for: .seconds(20)) } catch { return }
                if Task.isCancelled { return }
                _ = try? NeoCLISetup.runCLI(executable: webhelm,
                    arguments: ["session", "heartbeat", sid], environment: env)
            }
        }
    }

    static func run(platform: NeoAIPlatform? = nil, automatic: Bool = false,
                    approve: @MainActor @Sendable () throws -> Bool) async throws -> Outcome {
        guard !automatic || platform != nil else {
            throw failure("Automatic recovery requires one previously verified platform.")
        }
        try Task.checkCancellation()
        let startedAt = ProcessInfo.processInfo.systemUptime
        // A URL rotation must not open the foreground /setup preview or
        // activate Chrome. The Official Action uses its own leased Session.
        let preview = automatic ? nil : openSetupPreview(platform: platform)
        if preview != nil {
            NSLog("Neo setup preview ready in %.2f s", ProcessInfo.processInfo.systemUptime - startedAt)
        }
        let keepAlive = preview.map { maintainSetupPreview($0) }
        // On failed preflight or cancelled handoff, release only this exact
        // preview lease; stopping an already-released session is harmless.
        defer {
            keepAlive?.cancel()
            if let preview { releaseSetupPreview(preview) }
        }
        try await waitUntilReady(for: platform)
        try Task.checkCancellation()
        guard try await approve() else {
            return Outcome(message: "Neo connection cancelled. Remote access was not changed.", needsAttention: false)
        }
        try Task.checkCancellation()
        guard let resource = Bundle.main.url(forResource: "neo-connect-ai", withExtension: "mjs")
            ?? Bundle.main.url(forResource: "neo-connect-ai", withExtension: "mjs", subdirectory: "Scripts") else {
            throw failure("Missing bundled Connect AI workflow.")
        }
        // The user approves remote access through the native Setup window.
        // Wait for the existing tunnel to publish its public HTTPS address.
        var endpoint: String?
        for _ in 0..<120 {
            try Task.checkCancellation()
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
        // Read the installed catalog concurrently with remote verification.
        async let discoveredPlatforms = NeoAIPlatformCatalog.installed()
        // A recorded URL does not prove that the tunnel routes to *this* Neo.
        // Validate the OAuth discovery document before modifying any AI account.
        var verificationError: Error = failure("Public MCP endpoint is not reachable")
        var verified = false
        for attempt in 0..<20 {
            try Task.checkCancellation()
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
            "PATH": "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "NEO_SETUP_SUPPORT_DIRECTORY": NeoYPaths.supportDirectory.path
        ]) { _, configured in configured }
        let connectorName = NeoYDeploymentSettingsStore.load().effectiveAIConnectorName(endpoint: endpoint)
        // Rebind prior evidence to the current MCP identity before reading
        // connected statuses. A changed tunnel must invalidate stale checks.
        try NeoAIConnectionStore.rebind(to: endpoint, connectorName: connectorName)
        let available = try await discoveredPlatforms
        let platforms: [[String: Any]] = available.map { item in
            ["id": item.id, "title": item.title,
             "connected": NeoAIConnectionStore.isVerified(item.id,
                endpoint: endpoint, connectorName: connectorName),
             "state": NeoAIConnectionStore.displayState(item.id,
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
        NSLog("Neo setup preflight ready in %.2f s", ProcessInfo.processInfo.systemUptime - startedAt)
        keepAlive?.cancel()
        let output = try await runCoordinator(
            arguments: ["node", resource.path, endpoint, connectorName,
                        platform?.id ?? "", catalogFile.path, preview ?? "",
                        automatic ? "--auto-rebind" : ""],
            environment: env
        )
        guard output.status == 0,
              let data = output.stdout.data(using: .utf8),
              let receipt = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runID = receipt["run_id"] as? String,
              runID.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil,
              let setupStatus = receipt["status"] as? String,
              ["ready", "failed", "probe_required", "unsupported"].contains(setupStatus),
              receipt["connector_name"] as? String == connectorName,
              let bootstrap = receipt["bootstrap"] as? String,
              ["configured", "preserved", "unsupported", "waiting_user", "failed", "pending"].contains(bootstrap),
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
              current.effectiveAIConnectorName(endpoint: endpoint) == connectorName else {
            throw failure("Neo MCP URL changed during verification. Reconnect this provider using the new URL.")
        }
        let mcpReady = receipt["mcp_ready"] as? Bool == true
        let setupStage = receipt["setup_stage"] as? String ?? "verification_required"
        guard NeoAIConnectionStore.displayStates.contains(setupStage),
              (setupStage == "connected") == mcpReady ||
              (mcpReady && receipt["setup_stage"] == nil) else {
            throw failure("Official setup-neo returned an invalid setup stage.")
        }
        guard setupStatus != "ready" || (mcpReady && ["configured", "preserved", "unsupported"].contains(bootstrap)) else {
            throw failure("Official setup-neo returned an inconsistent readiness receipt.")
        }
        if mcpReady {
            try NeoAIConnectionStore.markVerified(connectedPlatform, endpoint: endpoint,
                connectorName: connectorName)
        } else {
            try NeoAIConnectionStore.recordSetupState(connectedPlatform, endpoint: endpoint,
                connectorName: connectorName, state: setupStage)
        }
        // The durable receipt remains recoverable until native validation
        // and persistence have completed. A failed acknowledgement is safe:
        // a later launch will replay the same receipt, not another Action.
        _ = try? await runCoordinator(arguments: ["node", resource.path, "--ack", runID],
                                      environment: env)
        let detail = receipt["message"] as? String ?? ""
        if setupStatus == "ready" {
            return Outcome(message: "Neo connection verified: \(connectedPlatform). " + (bootstrap == "preserved" ? "Existing account-wide default preserved; select this connector explicitly." : "Orchestrator bootstrap: \(bootstrap)."), needsAttention: false)
        }
        return Outcome(message: "Neo MCP: \(mcpReady ? "verified" : "not verified"). Orchestrator bootstrap: \(bootstrap). Setup: \(setupStatus). \(detail)", needsAttention: true, setupStage: setupStage)

    }

    /// File-backed child output survives a native UI restart without a
    /// broken stdout pipe. No Swift thread is blocked waiting for Node.
    private static func runCoordinator(arguments: [String], environment: [String: String]) async throws
        -> (stdout: String, stderr: String, status: Int32) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-connect-child-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let stdoutURL = directory.appendingPathComponent("out")
        let stderrURL = directory.appendingPathComponent("err")
        for url in [stdoutURL, stderrURL] {
            guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw failure("Unable to capture setup coordinator result.")
            }
        }
        let out = try FileHandle(forWritingTo: stdoutURL)
        let err = try FileHandle(forWritingTo: stderrURL)
        defer { try? out.close(); try? err.close() }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = arguments
        child.environment = environment
        child.standardOutput = out
        child.standardError = err
        let status: Int32 = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                child.terminationHandler = { process in
                    continuation.resume(returning: process.terminationStatus)
                }
                do {
                    try child.run()
                    if Task.isCancelled && child.isRunning { child.terminate() }
                } catch {
                    child.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        }, onCancel: {
            if child.isRunning { child.terminate() }
        })
        try Task.checkCancellation()
        return (try String(contentsOf: stdoutURL, encoding: .utf8),
                try String(contentsOf: stderrURL, encoding: .utf8), status)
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

    /// Quick Tunnel DNS can be published to Cloudflare before macOS's own
    /// resolver expires a negative cache entry. Do not claim one automated
    /// provider attempt until the *exact* OAuth issuer and protected MCP
    /// resource are genuinely reachable. Retry is bounded and cancellable.
    static func waitForPublicMCP(_ endpoint: String, attempts: Int = 40,
        probe: @escaping @Sendable (String) async throws -> Void = {
            try await NeoConnectAI.verifyPublicMCP($0)
        },
        pause: @escaping @Sendable () async throws -> Void = {
            try await NeoYSleep.sleep(for: .seconds(8))
        }) async throws {
        guard attempts > 0 && attempts <= 40 else {
            throw failure("Invalid tunnel readiness retry count")
        }
        var lastError: Error = failure("Neo public MCP was not reachable")
        for index in 0..<attempts {
            try Task.checkCancellation()
            do {
                try await probe(endpoint)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if index + 1 < attempts { try await pause() }
            }
        }
        throw lastError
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
