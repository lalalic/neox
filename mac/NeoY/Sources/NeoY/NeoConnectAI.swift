import Foundation

/// Native entrypoint for the one-time, local WebChat connection workflow.
enum NeoConnectAI {
    static let requiredRemoteTools: Set<String> = ["status", "shell", "fs"]

    static func run() throws -> String {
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
        for _ in 0..<45 {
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
            Thread.sleep(forTimeInterval: 1)
        }
        guard let endpoint else {
            throw failure("Remote MCP is not ready. Check the existing tunnel in Setup.")
        }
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

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "NeoConnectAI", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
