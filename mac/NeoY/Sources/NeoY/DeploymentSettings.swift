import Foundation
import CryptoKit

enum NeoYTunnelMode: String, Codable, CaseIterable, Identifiable {
    case off, quick, named
    var id: String { rawValue }
}

struct NeoYDeploymentSettings: Codable, Equatable {
    static let defaultPort: UInt16 = 6767
    var mcpPort: UInt16 = Self.defaultPort
    var tunnelMode: NeoYTunnelMode = .off
    var tunnelName: String = ""
    var publicHostname: String = ""
    /// Optional backwards-compatible DNS alias for user-owned named tunnels.
    /// The personal Neo Gateway uses a direct CNAME: its tunnel hostname is
    /// identical to publicHostname (my.neo.qili2.com). No Worker relay.
    var tunnelDNSHostname: String? = nil
    var configuredTunnelDNSHostname: String { tunnelDNSHostname ?? publicHostname }
    /// The user-configured display name for the AI connector (not the MCP hostname).
    /// Optional for backwards-compatible decoding of existing deployment.json files.
    var aiConnectorName: String? = nil
    var configuredAIConnectorName: String { aiConnectorName ?? "neo" }
    /// An explicit name is authoritative, including for temporary tunnels.
    /// With no explicit name, use an endpoint-specific identity so a fresh
    /// default installation cannot collide with another machine.
    /// Setup Actions must verify the existing exact-name endpoint before
    /// reusing or changing it after any tunnel rotation.
    func effectiveAIConnectorName(endpoint: String) -> String {
        guard tunnelMode == .quick, aiConnectorName == nil
        else { return configuredAIConnectorName }
        let digest = SHA256.hash(data: Data(endpoint.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return String(configuredAIConnectorName.prefix(50)) + "-" + digest
    }
    var preferredTunnelMode: NeoYTunnelMode? = nil
    var remoteTools: Set<String>? = nil
    var remoteFeatures: Set<String>? = nil // legacy; migrated to remoteTools on load
    var remoteProviders: Set<String>? = nil

    var enabledRemoteTools: Set<String> { remoteTools ?? [] }
    var enabledRemoteProviders: Set<String> { remoteProviders ?? [] }

    var localMCPURL: String { "http://127.0.0.1:\(mcpPort)/mcp" }

    /// The applied Neo Remote origin is shared by MCP and feature URLs.
    var publicOrigin: String? {
        guard tunnelMode != .off else { return nil }
        if tunnelMode == .named, !publicHostname.isEmpty {
            return "https://\(publicHostname)"
        }
        return NeoYDeploymentSettingsStore.quickTunnelURL()
    }

    func publicURL(path: String) -> String? {
        guard let publicOrigin, path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains("?"), !path.contains("#"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return nil }
        return publicOrigin + path
    }

    var publicMCPURL: String? { publicURL(path: "/mcp") }
    var publicVNCURL: String? { publicURL(path: "/vnc") }

    /// Build the candidate without writing it. A picker change must not alter
    /// the live transport, even when another setting is saved meanwhile.
    func applyingRemoteAddress(_ preferred: NeoYTunnelMode, hostname: String, enabled: Bool) throws -> Self {
        guard preferred == .quick || preferred == .named else {
            throw NSError(domain: "NeoY", code: 4, userInfo: [NSLocalizedDescriptionKey: "Choose Temporary or Own Domain"])
        }
        let trimmed = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preferred != .named || !trimmed.isEmpty else {
            throw NSError(domain: "NeoY", code: 5, userInfo: [NSLocalizedDescriptionKey: "Enter your own domain before applying"])
        }
        var candidate = self
        candidate.tunnelMode = enabled ? preferred : .off
        candidate.preferredTunnelMode = preferred
        candidate.publicHostname = trimmed
        return try candidate.validated()
    }

    /// Change only the applied transport state. Pending picker edits are not inputs.
    func settingRemoteEnabled(_ enabled: Bool) throws -> Self {
        // Older deployment.json files lack preferredTunnelMode. Preserve their
        // active mode before turning the transport off.
        let appliedPreference: NeoYTunnelMode
        if let preferredTunnelMode, preferredTunnelMode != .off {
            appliedPreference = preferredTunnelMode
        } else {
            appliedPreference = tunnelMode == .named ? .named : .quick
        }
        if !enabled {
            var candidate = self
            candidate.preferredTunnelMode = appliedPreference
            candidate.tunnelMode = .off
            return candidate
        }
        return try applyingRemoteAddress(appliedPreference, hostname: publicHostname, enabled: true)
    }

    /// Remote exposure is independent of the connection's applied address.
    func settingRemoteExposure(tools: Set<String>, providers: Set<String>) -> Self {
        var candidate = self
        candidate.remoteTools = NeoYRemoteToolCatalog.normalizeToolNames(tools)
        candidate.remoteFeatures = nil
        candidate.remoteProviders = providers
        return candidate
    }

    func validated() throws -> NeoYDeploymentSettings {
        let name = configuredAIConnectorName
        guard name.range(of: #"^[a-z][a-z0-9_-]{0,62}$"#, options: .regularExpression) != nil else {
            throw NSError(domain: "NeoY", code: 6, userInfo: [NSLocalizedDescriptionKey: "AI connector name must start with a lowercase letter and contain only lowercase letters, digits, hyphens, or underscores."])
        }
        if tunnelMode == .named {
            for hostname in [publicHostname, configuredTunnelDNSHostname] where !hostname.isEmpty {
                guard !NeoYRetiredPublicHostname.matches(hostname) else {
                    throw NSError(domain: "NeoY", code: 9, userInfo: [NSLocalizedDescriptionKey:
                        "Retired Neo hostname is not a personal gateway. Use my.neo.qili2.com directly through your named tunnel."])
                }
                guard hostname.contains("."), !hostname.contains("://"), !hostname.contains("/") else {
                    throw NSError(domain: "NeoY", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "Hostname must look like neo.example.com"])
                }
            }
        }
        return self
    }
}

/// Hostname retired from the public Neo.app gateway. Keep the exact legacy
/// value as a deny-list guard so an old settings file or edited tunnel YAML
/// cannot silently publish the previous alias again.
enum NeoYRetiredPublicHostname {
    static let legacy = "neoy.qili2.com"
    static let retiredTunnelOrigin = "neo-origin.qili2.com"

    static func matches(_ hostname: String) -> Bool {
        hostname.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased() == legacy ||
            hostname.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased() == retiredTunnelOrigin
    }

    static func matchesAudience(_ audience: String?) -> Bool {
        guard let audience, let hostname = URLComponents(string: audience)?.host else { return false }
        return matches(hostname)
    }

    static func appearsAsTunnelIngress(_ yaml: String) -> Bool {
        yaml.split(separator: "\n").contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- hostname:") else { return false }
            return matches(String(trimmed.dropFirst("- hostname:".count)))
        }
    }
}

enum NeoYDeploymentSettingsStore {
    static let directory = NeoYPaths.supportDirectory
    static let file = directory.appendingPathComponent("deployment.json")
    static let publicURLFile = directory.appendingPathComponent("public-url")

    static func load() -> NeoYDeploymentSettings {
        guard let data = try? Data(contentsOf: file),
              var value = try? JSONDecoder().decode(NeoYDeploymentSettings.self, from: data)
        else { return NeoYDeploymentSettings() }

        var migrated = false
        // Before direct Tunnel ingress, the personal domain was Worker-fronted
        // through an extra neo-origin hostname. Drop that stale alias so a
        // future setup Apply cannot recreate or route to the retired domain.
        if value.publicHostname.lowercased() == "my.neo.qili2.com",
           value.tunnelDNSHostname?.lowercased() == NeoYRetiredPublicHostname.retiredTunnelOrigin {
            value.tunnelDNSHostname = nil
            migrated = true
        }
        // 9224 was NeoY's pre-v2.2 default. There was no explicit-port marker
        // in that schema, so preserve every non-legacy value and migrate 9224.
        if value.mcpPort == 9224 {
            value.mcpPort = NeoYDeploymentSettings.defaultPort
            migrated = true
        }
        // Remote access is explicit. Migrate the old feature buckets to exact
        // public tool names so the UI and enforcement use the same contract.
        if value.remoteTools == nil {
            if let legacy = value.remoteFeatures {
                value.remoteTools = NeoYRemoteToolCatalog.migrateLegacyFeatures(legacy)
            } else if value.tunnelMode != .off {
                let config = (try? NeoYFileControlPlaneStore(directory: NeoYPaths.supportDirectory)
                    .loadOrCreate().document.configuration) ?? NeoYControlPlaneConfiguration()
                value.remoteTools = NeoYRemoteToolCatalog.legacyAllRemoteToolNames(configuration: config)
            } else {
                value.remoteTools = []
            }
            migrated = true
        }
        if let selected = value.remoteTools {
            let normalized = NeoYRemoteToolCatalog.normalizeToolNames(selected)
            if normalized != selected {
                value.remoteTools = normalized
                migrated = true
            }
        }
        if value.remoteFeatures != nil {
            value.remoteFeatures = nil
            migrated = true
        }
        if value.remoteProviders == nil {
            value.remoteProviders = []
            migrated = true
        }
        if migrated { try? save(value) }
        return value
    }

    static func save(_ settings: NeoYDeploymentSettings) throws {
        let value = try settings.validated()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        // Reconcile URL-bound connection proofs on an explicit address change.
        // Never claim remote verification when the MCP host/name has changed.
        if let endpoint = value.publicMCPURL {
            do {
                try NeoAIConnectionStore.rebind(to: endpoint,
                                                connectorName: value.effectiveAIConnectorName(endpoint: endpoint))
            } catch {
                // The validated deployment setting has already been saved.
                // A corrupt user-owned proof file must not disable Remote MCP.
                NSLog("Neo AI URL proof reconciliation failed: %@", error.localizedDescription)
            }
        }
    }

    static func quickTunnelURL() -> String? {
        guard let value = try? String(contentsOf: publicURLFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              value.hasPrefix("https://") else { return nil }
        return value
    }
}
