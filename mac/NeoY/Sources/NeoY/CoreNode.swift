import Foundation
import Network

enum NeoYNodeKind: String, Codable, Sendable {
    case neoyPeer = "neoy-peer"
    case neoNode = "neo-node"
}

struct NeoYNodeConfiguration: Codable, Equatable, Sendable {
    let name: String
    let url: String
    let kind: NeoYNodeKind
    let token: String?
    var isEnabled: Bool = true
    var registrationID: String? = nil
}

actor NeoYNodeStore {
    private let file: URL
    private var nodes: [NeoYNodeConfiguration] = []

    init(file: URL = NeoYPaths.supportDirectory.appendingPathComponent("trusted-nodes.json")) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let values = try? JSONDecoder().decode([NeoYNodeConfiguration].self, from: data) {
            nodes = values
        }
    }

    func list() -> [NeoYNodeConfiguration] {
        nodes.sorted { $0.name < $1.name }
    }

    func get(_ name: String) -> NeoYNodeConfiguration? {
        nodes.first { $0.name == name }
    }

    func upsert(_ node: NeoYNodeConfiguration) throws {
        let previous=nodes.first{$0.name==node.name}
        var registered=node
        // Re-pairing after removal (or a different endpoint/credential)
        // creates a new identity and cannot revive an old OAuth device grant.
        if let previous,previous.url==node.url,previous.kind==node.kind,
            previous.token==node.token,previous.isEnabled==node.isEnabled{
            registered.registrationID=previous.registrationID ?? UUID().uuidString
        }else{registered.registrationID=UUID().uuidString}
        nodes.removeAll { $0.name == node.name }
        nodes.append(registered)
        try persist()
    }

    func remove(_ name: String) throws {
        guard nodes.contains(where: { $0.name == name }) else {
            throw NeoYCoreError.notFound("node '\(name)' not found")
        }
        nodes.removeAll { $0.name == name }
        try persist()
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(nodes).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

actor NeoYNodeService {
    private let store: NeoYNodeStore
    private static var allowedRemoteCoreTools: Set<String> { NeoYCoreRuntime.toolNames }
    private static let clusterAliases: Set<String> = ["exec", "fs"]

    init(store: NeoYNodeStore = NeoYNodeStore()) {
        self.store = store
    }

    func execute(_ raw: String) async throws -> String {
        let parsed = try NeoYCommandLine.parse(raw)
        guard let verb = parsed.tokens.first else { return Self.help }
        switch verb {
        case "help": return Self.help
        case "local":
            return localIdentity()
        case "token":
            return localToken()
        case "discover":
            return try await discover(parsed.tokens)
        case "list":
            return NeoYCoreJSON.encode(await store.list().map { PublicNode($0) })
        case "pair":
            return try await pair(parsed.tokens)
        case "add":
            return try await add(parsed.tokens)
        case "remove":
            guard parsed.tokens.count == 2 else { throw NeoYCoreError.invalidCommand("usage: remove <name>") }
            try await store.remove(parsed.tokens[1])
            return "{\"ok\":true,\"name\":\"\(escape(parsed.tokens[1]))\"}"
        case "status":
            guard parsed.tokens.count == 2, let node = await store.get(parsed.tokens[1]) else {
                throw NeoYCoreError.notFound("usage: status <trusted-node>")
            }
            return try await status(node)
        case "invoke":
            return try await invoke(parsed)
        default:
            throw NeoYCoreError.invalidCommand("unknown node command '\(verb)'; run 'help'")
        }
    }

    private struct PublicNode: Codable {
        let name: String
        let url: String
        let kind: String
        let enabled: Bool

        init(_ node: NeoYNodeConfiguration) {
            name = node.name
            url = node.url
            kind = node.kind.rawValue
            enabled = node.isEnabled
        }
    }

    private struct DiscoveredNode: Codable, Sendable {
        let name: String
        let endpoint: String
    }

    private final class DiscoveryAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: DiscoveredNode] = [:]

        func update(_ results: Set<NWBrowser.Result>) {
            lock.lock()
            defer { lock.unlock() }
            for result in results {
                let endpoint = String(describing: result.endpoint)
                let name: String
                switch result.endpoint {
                case .service(let serviceName, _, _, _): name = serviceName
                default: name = endpoint
                }
                values[endpoint] = DiscoveredNode(name: name, endpoint: endpoint)
            }
        }

        func snapshot() -> [DiscoveredNode] {
            lock.lock()
            defer { lock.unlock() }
            return values.values.sorted { $0.name < $1.name }
        }
    }

    private func discover(_ tokens: [String]) async throws -> String {
        var seconds = 2.0
        if tokens.count == 3, tokens[1] == "--seconds", let value = Double(tokens[2]) {
            seconds = min(max(value, 0.25), 10)
        } else if tokens.count != 1 {
            throw NeoYCoreError.invalidCommand("usage: discover [--seconds 0.25...10]")
        }

        let accumulator = DiscoveryAccumulator()
        let browser = NWBrowser(for: .bonjour(type: "_mcp._tcp", domain: "local."), using: .tcp)
        let queue = DispatchQueue(label: "neoy.node.discovery")
        browser.browseResultsChangedHandler = { results, _ in
            accumulator.update(results)
        }
        browser.start(queue: queue)
        try? await Task.sleep(for: .seconds(seconds))
        browser.cancel()
        return NeoYCoreJSON.encode(accumulator.snapshot())
    }

    func pairNode(name: String, url: String, token: String?) async throws {
        var arguments = ["pair", name, url]
        if let token, !token.isEmpty { arguments.append(token) }
        _ = try await pair(arguments)
    }

    private func pair(_ tokens: [String]) async throws -> String {
        guard tokens.count == 3 || tokens.count == 4 else {
            throw NeoYCoreError.invalidCommand("usage: pair <name> <mcp-url> [core-token]")
        }
        let token = tokens.count == 4 ? tokens[3] : nil
        let provisional = NeoYNodeConfiguration(name: tokens[1], url: tokens[2], kind: .neoNode, token: token)
        guard let url = URL(string: securedURL(provisional)) else {
            throw NeoYCoreError.invalidCommand("invalid node MCP URL")
        }
        let result = try await rpc(url: url, method: "tools/list", params: [:])
        let tools = (result as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        let kind: NeoYNodeKind
        if names.contains("shell_exec") && (names.contains("fs_read") || names.contains("fs_write")) {
            kind = .neoNode
        } else if !names.isDisjoint(with: Self.allowedRemoteCoreTools) {
            kind = .neoyPeer
        } else {
            throw NeoYCoreError.operationFailed("endpoint is not a supported Neo peer or neo-node")
        }
        let node = NeoYNodeConfiguration(name: tokens[1], url: tokens[2], kind: kind, token: token)
        try await store.upsert(node)
        return NeoYCoreJSON.encode(PublicNode(node))
    }

    private func add(_ tokens: [String]) async throws -> String {
        let requestedRuntime = try NeoYNodeRuntime.requested(tokens)
        let name = tokens[1]
        guard !name.isEmpty, name.utf8.count <= 64,
              name.utf8.first.map({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }) == true,
              name.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }) else {
            throw NeoYCoreError.invalidCommand("node name must be 1-64 ASCII letters/digits/_/- starting with a letter or digit")
        }
        let ssh = try NeoYSSHAddress.parse(tokens[3])
        let reverseBootstrap = ssh.isLoopback && ssh.port != 22

        let probe = try NeoYSSHBootstrap.ssh(
            ssh,
            command: """
            cfg="$HOME/.config/neo-node/node.env"
            root="$HOME/.local/share/neo-node"
            previous=none
            if test -f "$cfg"; then
                previous="$(sed -n 's/^NODE_RUNTIME=//p' "$cfg" | head -n 1)"
                if test -z "$previous"; then
                    case "$(readlink "$HOME/.local/bin/neo-node" 2>/dev/null || true)" in
                        */neo-node.mjs) previous=nodejs ;;
                        */neo-cluster-rust) previous=rust ;;
                        *) if test -f "$root/neo-cluster-rust" && ! test -f "$root/neo-node.mjs"; then previous=rust
                           elif test -f "$root/neo-node.mjs" && ! test -f "$root/neo-cluster-rust"; then previous=nodejs
                           else previous=unknown; fi ;;
                    esac
                fi
            fi
            node_bin="$(command -v node 2>/dev/null || true)"
            for candidate in /opt/homebrew/bin/node /usr/local/bin/node "$HOME/.local/bin/node"; do
                if test -z "$node_bin" && test -x "$candidate"; then node_bin="$candidate"; fi
            done
            printf 'NEOY_HOME=%s\\nNEOY_CONN=%s\\nNEOY_OS=%s\\nNEOY_ARCH=%s\\nNEOY_RUNTIME=%s\\nNEOY_NODE=%s\\n' "$HOME" "$SSH_CONNECTION" "$(uname -s)" "$(uname -m)" "$previous" "$node_bin"
            """
        )
        guard probe.exitCode == 0 else {
            throw NeoYCoreError.operationFailed("SSH bootstrap failed: \(probe.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let probeValues = Dictionary(uniqueKeysWithValues: probe.stdout.split(separator: "\n").compactMap { line -> (String, String)? in
            guard let split = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<split]), String(line[line.index(after: split)...]))
        })
        guard let remoteHome = probeValues["NEOY_HOME"], !remoteHome.isEmpty,
              probeValues["NEOY_OS"] == "Darwin",
              ["x86_64", "arm64"].contains(probeValues["NEOY_ARCH"] ?? "") else {
            throw NeoYCoreError.operationFailed("neo-node requires an x86_64 or arm64 macOS host")
        }

        let previousValue = probeValues["NEOY_RUNTIME"] ?? "unknown"
        let selected = try NeoYNodeRuntime.select(requested: requestedRuntime, existing: previousValue)
        let previous = NeoYNodeRuntime(rawValue: previousValue)
        let nodeBinary = probeValues["NEOY_NODE"] ?? ""
        if selected == .nodejs || previous == .nodejs {
            guard nodeBinary.hasPrefix("/") else {
                throw NeoYCoreError.operationFailed("neo-node requires an authorized Node.js installation on the remote Mac")
            }
            let check = try NeoYSSHBootstrap.ssh(ssh, command: shellQuote(nodeBinary) + " -e 'if (Number(process.versions.node.split(\".\")[0]) < 18) process.exit(1)'")
            guard check.exitCode == 0 else {
                throw NeoYCoreError.operationFailed("neo-node requires Node.js 18 or newer")
            }
        }

        let hub: NeoYSSHBootstrap.ReverseSSH
        if reverseBootstrap {
            let processes = try NeoYSSHBootstrap.ssh(
                ssh,
                command: "ps ax -o command= | grep '[s]sh ' | grep -- '-R' || true"
            )
            guard let detected = NeoYSSHBootstrap.parseReverseSSH(from: processes.stdout) else {
                throw NeoYCoreError.operationFailed("reverse SSH bootstrap detected, but the node's outbound reverse SSH process could not be identified")
            }
            hub = detected
        } else {
            let clientIP = probeValues["NEOY_CONN"]?.split(separator: " ").first.map(String.init) ?? ""
            guard !clientIP.isEmpty else {
                throw NeoYCoreError.operationFailed("SSH bootstrap could not determine Neo address from SSH_CONNECTION")
            }
            hub = .init(target: "\(NSUserName())@\(clientIP)", port: 22, identityFile: nil)
        }

        let hubMCPPort = reverseBootstrap ? try allocateHubPort() : 0
        let directToken = reverseBootstrap ? nil : UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let localMCPPort = 8789
        let remoteRoot = "\(remoteHome)/.local/share/neo-node"
        let remoteConfig = "\(remoteHome)/.config/neo-node"
        let mkdir = try NeoYSSHBootstrap.ssh(
            ssh,
            command: "mkdir -p \(shellQuote(remoteRoot)) \(shellQuote(remoteConfig)) \(shellQuote(remoteHome + "/.local/bin"))"
        )
        guard mkdir.exitCode == 0 else {
            throw NeoYCoreError.operationFailed("failed to prepare neo-node directories: \(mkdir.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        // Stage the selected runtime and verify its version before stopping
        // the installed service. No automatic fallback to another runtime.
        let currentRuntime = remoteRoot + "/" + selected.fileName
        let transaction = remoteRoot + "/.upgrade-" + UUID().uuidString
        let stagedRuntime = transaction + "/" + selected.fileName
        let oldConfig = remoteConfig + "/node.env"
        let backupConfig = transaction + "/node.env"
        let backupRuntime = transaction + "/previous-runtime"
        let prepared = transaction + "/prepared"
        let activated = transaction + "/activated"
        let configActivated = transaction + "/config-activated"
        let wasRunning = transaction + "/was-running"
        let cli = remoteHome + "/.local/bin/neo-node"
        let plist = remoteHome + "/Library/LaunchAgents/com.neo.node." + name + ".plist"
        let backupCLI = transaction + "/cli"
        let backupPlist = transaction + "/launch-agent.plist"
        let clean = "rm -rf " + shellQuote(transaction)
        let runtime = try nodeRuntimeResource(selected.fileName)
        let reference = try nodeRuntimeResource(NeoYNodeRuntime.rust.fileName)
        // Version checks are config-independent and never use a live token.
        let versionEnv = "NEO_NODE_CONFIG=/dev/null NODE_ACCESS_TOKEN=00000000000000000000000000000000 "
        let localVersion = try NeoYSSHBootstrap.run("/usr/bin/env", ["NEO_NODE_CONFIG=/dev/null", "NODE_ACCESS_TOKEN=00000000000000000000000000000000", reference.path, "--version"])
        guard localVersion.exitCode == 0 else {
            throw NeoYCoreError.operationFailed("bundled neo-node reference version failed verification")
        }
        func runner(_ kind: NeoYNodeRuntime, _ file: String) -> String {
            (kind == .nodejs ? shellQuote(nodeBinary) + " " : "") + shellQuote(file)
        }
        let selectedRunner = runner(selected, currentRuntime)
        let stageRunner = runner(selected, stagedRuntime)
        let oldRunner = previous.map { runner($0, remoteRoot + "/" + $0.fileName) }
        let stageDir = try NeoYSSHBootstrap.ssh(ssh, command: "mkdir -m 700 " + shellQuote(transaction))
        guard stageDir.exitCode == 0 else { throw NeoYCoreError.operationFailed("failed to prepare node upgrade") }
        do {
            let copied = try NeoYSSHBootstrap.scp(runtime, to: ssh, remotePath: stagedRuntime)
            guard copied.exitCode == 0 else { throw NeoYCoreError.operationFailed("failed to stage selected neo-node runtime") }
            let checked = try NeoYSSHBootstrap.ssh(ssh, command: "chmod 755 \(shellQuote(stagedRuntime)); " + versionEnv + stageRunner + " --version")
            guard checked.exitCode == 0,
                  checked.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == localVersion.stdout.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw NeoYCoreError.operationFailed("remote \(selected.rawValue) neo-node version verification failed")
            }
        } catch {
            _ = try? NeoYSSHBootstrap.ssh(ssh, command: clean)
            throw error
        }

        let mode = reverseBootstrap ? "session" : "persistent"
        let env = [
            "NODE_NAME=\(name)",
            "NODE_MODE=\(mode)",
            "NODE_RUNTIME=\(selected.rawValue)",
            "HUB_SSH_TARGET=\(hub.target)",
            "HUB_SSH_PORT=\(hub.port)",
            "NODE_REVERSE_PORT=\(reverseBootstrap ? String(hubMCPPort) : "")",
            "NODE_ACCESS_TOKEN=\(directToken ?? "")",
            "LOCAL_MCP_PORT=\(localMCPPort)",
            "NODE_ROOT=\(remoteRoot)",
            "NODE_BIN=\(nodeBinary)",
            "NODE_SSH_KEY=\(hub.identityFile ?? "")"
        ].joined(separator: "\n") + "\n"
        let encoded = Data(env.utf8).base64EncodedString()
        let stopPrevious = oldRunner.map { old in
            // Do not execute a stopped runtime merely to remove it. An active
            // previous service must stop successfully before replacement.
            "if /usr/bin/curl -fsS --max-time 2 http://127.0.0.1:\(localMCPPort)/healthz >/dev/null 2>&1; then touch \(shellQuote(wasRunning)); \(old) stop; fi"
        } ?? ":"
        let installCommand = [
            "set -e",
            "umask 077",
            "if test -f \(shellQuote(oldConfig)); then cp -p \(shellQuote(oldConfig)) \(shellQuote(backupConfig)); fi",
            "if test -f \(shellQuote(currentRuntime)); then cp -p \(shellQuote(currentRuntime)) \(shellQuote(backupRuntime)); fi",
            "if test -e \(shellQuote(cli)) || test -L \(shellQuote(cli)); then cp -pP \(shellQuote(cli)) \(shellQuote(backupCLI)); fi",
            "if test -f \(shellQuote(plist)); then cp -p \(shellQuote(plist)) \(shellQuote(backupPlist)); fi",
            "touch \(shellQuote(prepared))",
            stopPrevious,
            "touch \(shellQuote(activated))",
            "mv -f \(shellQuote(stagedRuntime)) \(shellQuote(currentRuntime))",
            "printf %s \(shellQuote(encoded)) | base64 -D > \(shellQuote(transaction + "/node.env.next"))",
            "mv -f \(shellQuote(transaction + "/node.env.next")) \(shellQuote(oldConfig))",
            "touch \(shellQuote(configActivated))",
            "\(selectedRunner) install",
            "\(selectedRunner) start"
        ].joined(separator: "; ")
        let restorePrevious = oldRunner.map { "\($0) install && \($0) start" } ?? ":"
        let rollback = """
        set -e
        if test -f \(shellQuote(prepared)); then
            if test -f \(shellQuote(configActivated)); then
                \(selectedRunner) stop >/dev/null 2>&1
                \(selectedRunner) uninstall-persistence >/dev/null 2>&1
            fi
            if test -f \(shellQuote(activated)); then
                if test -f \(shellQuote(backupRuntime)); then
                    cp -p \(shellQuote(backupRuntime)) \(shellQuote(currentRuntime + ".rollback")); mv -f \(shellQuote(currentRuntime + ".rollback")) \(shellQuote(currentRuntime))
                else
                    rm -f \(shellQuote(currentRuntime))
                fi
            fi
            if test -f \(shellQuote(backupConfig)); then
                cp -p \(shellQuote(backupConfig)) \(shellQuote(oldConfig + ".rollback")); mv -f \(shellQuote(oldConfig + ".rollback")) \(shellQuote(oldConfig))
            else
                rm -f \(shellQuote(oldConfig))
            fi
            if test -f \(shellQuote(wasRunning)); then
                \(restorePrevious)
            elif test -f \(shellQuote(configActivated)); then
                rm -f \(shellQuote(cli)) \(shellQuote(plist))
                if test -e \(shellQuote(backupCLI)) || test -L \(shellQuote(backupCLI)); then cp -pP \(shellQuote(backupCLI)) \(shellQuote(cli)); fi
                if test -f \(shellQuote(backupPlist)); then cp -p \(shellQuote(backupPlist)) \(shellQuote(plist)); fi
            fi
        fi
        \(clean)
        """
        func rollbackFailure() -> String {
            do {
                let restored = try NeoYSSHBootstrap.ssh(ssh, command: rollback)
                if restored.exitCode == 0 { return "previous configuration restored" }
            } catch {}
            return "rollback failed; preserved upgrade evidence at \(transaction)"
        }
        do {
            let installed = try NeoYSSHBootstrap.ssh(ssh, command: installCommand)
            guard installed.exitCode == 0 else {
                throw NeoYCoreError.operationFailed("failed to install/start \(selected.rawValue) neo-node")
            }
        } catch {
            throw NeoYCoreError.operationFailed("\(error.localizedDescription); \(rollbackFailure())")
        }

        let mcpURL = reverseBootstrap ? "http://127.0.0.1:\(hubMCPPort)/mcp" : "http://\(ssh.host):\(localMCPPort)/mcp"
        var lastError = "neo-node MCP did not become reachable"
        for _ in 0..<20 {
            do {
                let paired = try await pair(["pair", name, mcpURL] + (directToken.map { [$0] } ?? []))
                _ = try? NeoYSSHBootstrap.ssh(ssh, command: clean)
                return paired
            } catch {
                lastError = error.localizedDescription
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        throw NeoYCoreError.operationFailed("\(lastError); \(rollbackFailure())")
    }

    private func allocateHubPort() throws -> Int {
        for port in 28780...29779 {
            let result = try NeoYSSHBootstrap.run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"])
            if result.exitCode != 0 { return port }
        }
        throw NeoYCoreError.operationFailed("no available local port for neo-node MCP tunnel")
    }

    private func nodeRuntimeResource(_ name: String) throws -> URL {
        guard let resources = Bundle.main.resourceURL else {
            throw NeoYCoreError.operationFailed("Neo bundle resources are unavailable")
        }
        let candidates = [
            resources.appendingPathComponent("Scripts/neo-node/\(name)"),
            resources.appendingPathComponent("neo-node/\(name)"),
            resources.appendingPathComponent(name)
        ]
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw NeoYCoreError.operationFailed("bundled neo-node runtime is missing \(name)")
        }
        return url
    }

    private func authorizeNodePublicKey(_ key: String) throws {
        guard !key.isEmpty else { throw NeoYCoreError.operationFailed("neo-node returned an empty SSH public key") }
        let sshDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        let authorized = sshDirectory.appendingPathComponent("authorized_keys")
        try FileManager.default.createDirectory(at: sshDirectory, withIntermediateDirectories: true)
        var current = (try? String(contentsOf: authorized, encoding: .utf8)) ?? ""
        if !current.split(separator: "\n").contains(where: { String($0) == key }) {
            if !current.isEmpty && !current.hasSuffix("\n") { current += "\n" }
            current += key + "\n"
            try current.write(to: authorized, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authorized.path)
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func status(_ node: NeoYNodeConfiguration) async throws -> String {
        guard node.isEnabled, let url = URL(string: securedURL(node)) else {
            throw NeoYCoreError.operationFailed("node '\(node.name)' is disabled or has an invalid URL")
        }
        let result = try await rpc(url: url, method: "tools/list", params: [:])
        let tools = (result as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        struct Status: Codable {
            let name: String
            let url: String
            let kind: String
            let reachable: Bool
            let coreTools: [String]
        }
        let remoteNames = Set(tools.compactMap { $0["name"] as? String })
        let names: [String]
        switch node.kind {
        case .neoyPeer:
            names = remoteNames.filter { Self.allowedRemoteCoreTools.contains($0) }.sorted()
        case .neoNode:
            var mapped: [String] = []
            if remoteNames.contains("shell_exec") { mapped.append("exec") }
            if remoteNames.contains("fs_read") || remoteNames.contains("fs_write") || remoteNames.contains("fs_list") { mapped.append("fs") }
            names = mapped
        }
        return NeoYCoreJSON.encode(Status(name: node.name, url: node.url, kind: node.kind.rawValue, reachable: true, coreTools: names))
    }

    private func invoke(_ parsed: NeoYCommandLine.Parsed) async throws -> String {
        guard parsed.tokens.count >= 3 else {
            throw NeoYCoreError.invalidCommand("usage: invoke <node> <core-tool> -- <command>")
        }
        let name = parsed.tokens[1]
        let tool = parsed.tokens[2]
        guard Self.allowedRemoteCoreTools.contains(tool) || Self.clusterAliases.contains(tool) else {
            throw NeoYCoreError.unauthorized("'\(tool)' is not part of the canonical remote Core contract")
        }
        guard let node = await store.get(name), node.isEnabled,
              let url = URL(string: securedURL(node)) else {
            throw NeoYCoreError.notFound("trusted node '\(name)' not found or disabled")
        }
        let command = parsed.remainder ?? "help"
        let result: Any
        switch node.kind {
        case .neoyPeer:
            let (providerTool, arguments) = try peerInvocation(tool, command: command)
            result = try await rpc(url: url, method: "tools/call", params: [
                "name": providerTool,
                "arguments": arguments
            ])
        case .neoNode:
            result = try await invokeNeoNode(url: url, tool: tool, command: command)
        }
        struct RemoteResult: Codable {
            let node: String
            let tool: String
            let result: String
        }
        let text: String
        if let object = result as? [String: Any],
           let content = object["content"] as? [[String: Any]],
           let first = content.first,
           let value = first["text"] as? String {
            text = value
        } else {
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
            text = String(decoding: data, as: UTF8.self)
        }
        return NeoYCoreJSON.encode(RemoteResult(node: name, tool: tool, result: text))
    }

    private func peerInvocation(_ tool: String, command: String) throws -> (String, [String: Any]) {
        if tool == "setup" || tool == "cluster" {
            return (tool, ["command": command])
        }
        let parsed = try NeoYCommandLine.parse(command)
        if tool == "exec" {
            guard let value = parsed.remainder, !value.isEmpty else { throw NeoYCoreError.invalidCommand("exec requires a command after --") }
            return ("shell", ["command": "exec", "args": ["command": value]])
        }
        if tool == "fs", let verb = parsed.tokens.first, ["read", "write", "append", "list"].contains(verb) {
            switch verb {
            case "read":
                guard parsed.tokens.count >= 2 else { throw NeoYCoreError.invalidCommand("usage: fs read <path>") }
                return ("fs", ["command": "read", "args": ["path": parsed.tokens[1]]])
            case "write", "append":
                guard parsed.tokens.count >= 2, let value = parsed.remainder else { throw NeoYCoreError.invalidCommand("usage: fs \(verb) <path> -- <content>") }
                return ("fs", ["command": "write", "args": ["path": parsed.tokens[1], "content": value, "append": verb == "append"]])
            case "list":
                return ("fs", ["command": "list", "args": ["path": parsed.tokens.count > 1 ? parsed.tokens[1] : "."]])
            default: break
            }
        }
        if Self.allowedRemoteCoreTools.contains(tool) {
            guard let data = command.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NeoYCoreError.invalidCommand("cluster invoke for '\(tool)' requires a JSON object after --")
            }
            return (tool, object)
        }
        throw NeoYCoreError.invalidCommand("unsupported cluster compatibility alias '\(tool)'")
    }


    private func invokeNeoNode(url: URL, tool: String, command: String) async throws -> Any {
        switch tool {
        case "exec":
            let parsed = try NeoYCommandLine.parse(command)
            guard parsed.tokens.first == "run" else {
                throw NeoYCoreError.invalidCommand("Neo nodes currently support: exec run [--cwd <path>] [--timeout-ms <ms>] -- <command>")
            }
            var cwd: String?
            var timeout: Int?
            var i = 1
            while i < parsed.tokens.count {
                if parsed.tokens[i] == "--cwd", i + 1 < parsed.tokens.count { cwd = parsed.tokens[i + 1]; i += 2; continue }
                if parsed.tokens[i] == "--timeout-ms", i + 1 < parsed.tokens.count { timeout = Int(parsed.tokens[i + 1]); i += 2; continue }
                i += 1
            }
            guard let shellCommand = parsed.remainder, !shellCommand.isEmpty else {
                throw NeoYCoreError.invalidCommand("exec run requires a command after --")
            }
            var arguments: [String: Any] = ["command": shellCommand]
            if let cwd { arguments["cwd"] = cwd }
            if let timeout { arguments["timeout_ms"] = timeout }
            return try await rpc(url: url, method: "tools/call", params: ["name": "shell_exec", "arguments": arguments])

        case "fs":
            let parsed = try NeoYCommandLine.parse(command)
            guard let verb = parsed.tokens.first else { throw NeoYCoreError.invalidCommand("fs command is required") }
            switch verb {
            case "read":
                guard parsed.tokens.count >= 2 else { throw NeoYCoreError.invalidCommand("usage: fs read <path> [--max-bytes N]") }
                var arguments: [String: Any] = ["path": parsed.tokens[1]]
                if let index = parsed.tokens.firstIndex(of: "--max-bytes"), index + 1 < parsed.tokens.count, let value = Int(parsed.tokens[index + 1]) { arguments["max_bytes"] = value }
                return try await rpc(url: url, method: "tools/call", params: ["name": "fs_read", "arguments": arguments])
            case "write", "append":
                guard parsed.tokens.count >= 2, let content = parsed.remainder else { throw NeoYCoreError.invalidCommand("usage: fs \(verb) <path> -- <content>") }
                return try await rpc(url: url, method: "tools/call", params: ["name": "fs_write", "arguments": ["path": parsed.tokens[1], "content": content, "append": verb == "append"]])
            case "list":
                let path = parsed.tokens.count >= 2 ? parsed.tokens[1] : "."
                var arguments: [String: Any] = ["path": path]
                if let index = parsed.tokens.firstIndex(of: "--limit"), index + 1 < parsed.tokens.count, let value = Int(parsed.tokens[index + 1]) { arguments["limit"] = value }
                return try await rpc(url: url, method: "tools/call", params: ["name": "fs_list", "arguments": arguments])
            default:
                throw NeoYCoreError.invalidCommand("Neo nodes currently support: fs read|write|append|list")
            }
        default:
            throw NeoYCoreError.unauthorized("Neo nodes currently expose canonical exec and fs only")
        }
    }

    private func localIdentity() -> String {
        struct Identity: Codable {
            let host: String
            let bundle: String
            let version: String
            let coreURL: String
        }
        let base = NeoYDeploymentSettingsStore.load().localMCPURL
        return NeoYCoreJSON.encode(Identity(
            host: Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            bundle: Bundle.main.bundleIdentifier ?? "com.neox.neoy",
            version: NeoYCoreRuntime.version,
            coreURL: NeoYCoreAuth.url(base)
        ))
    }

    private func localToken() -> String {
        struct Token: Codable {
            let token: String
            let localCoreURL: String
            let publicCoreURL: String?
        }
        let settings = NeoYDeploymentSettingsStore.load()
        return NeoYCoreJSON.encode(Token(
            token: NeoYCoreAuth.token(),
            localCoreURL: NeoYCoreAuth.url(settings.localMCPURL),
            publicCoreURL: settings.publicMCPURL.map(NeoYCoreAuth.url)
        ))
    }

    private func securedURL(_ node: NeoYNodeConfiguration) -> String {
        guard let token = node.token, !token.isEmpty, var components = URLComponents(string: node.url) else { return node.url }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "token" }
        items.append(URLQueryItem(name: "token", value: token))
        components.queryItems = items
        return components.string ?? node.url
    }

    private func rpc(url: URL, method: String, params: [String: Any]) async throws -> Any {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let token = components.queryItems?.first(where: { $0.name == "token" })?.value {
            request.setValue(token, forHTTPHeaderField: "x-neo-node-token")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": "neoy-node",
            "method": method,
            "params": params
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NeoYCoreError.operationFailed("remote node HTTP request failed")
        }
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NeoYCoreError.operationFailed("remote node returned invalid JSON")
        }
        if let error = envelope["error"] as? [String: Any] {
            throw NeoYCoreError.operationFailed(error["message"] as? String ?? "remote node error")
        }
        return envelope["result"] ?? NSNull()
    }

    private func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    static let help = """
    cluster — trusted Neo cluster nodes
      local
      token
      discover [--seconds N]
      list
      add <name> --ssh <user>@<host>[#port=<port>] [--runtime rust|nodejs]
      pair <name> <mcp-url> [core-token]
      remove <name>
      status <name>
      invoke <name> <core-tool> -- <arguments>
    Neo peers use the direct Core tool name. setup/cluster accept command text;
    Core tools and apply_patch accept a JSON argument object.
    Mini neo-node compatibility aliases remain exec and fs.
    SSH port defaults to 22. 'add' bootstraps the selected mini neo-node runtime over SSH and pairs it. New nodes default to Rust; existing nodes retain their configured runtime unless explicitly changed. Node.js requires an existing authorized Node.js 18+ installation. A loopback SSH target on a non-default port is treated as reverse-SSH bootstrap and uses session mode without LaunchAgent. Pairing remains available for already-running endpoints.
    """
}

enum NeoYNodeTools {
    static func tools(service: NeoYNodeService) -> [ToolDefinition] {
        [
            ToolDefinition(
                name: "cluster",
                description: "Trusted cluster discovery/pairing/status and canonical invocation across Neo peers or neo-nodes. Call with command='help' for grammar.",
                parameters: NeoYCoreJSON.string("CLI-like remote-node command; use 'help' for grammar")
            ) { arguments in
                try await service.execute(NeoYCoreJSON.command(from: arguments))
            }
        ]
    }
}
