import CryptoKit
import Foundation

/// Only a successful, matching remote Neo MCP tool call can write a record.
/// No provider credentials, sessions, or intermediate setup statuses are saved.
enum NeoAIConnectionStore {
    private struct Evidence: Codable, Equatable {
        let endpointFingerprint: String
        let connectorName: String
    }

    private struct Document: Codable {
        let version: Int
        var verified: [String: Evidence]
    }

    private static let guardLock = NSLock()
    static var file: URL { NeoYPaths.supportDirectory.appendingPathComponent("verified-ai-connections.json") }

    private static func fingerprint(_ endpoint: String) -> String {
        SHA256.hash(data: Data(endpoint.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func load(from url: URL) throws -> Document {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Document(version: 1, verified: [:])
        }
        let result = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        guard result.version == 1 else {
            throw NSError(domain: "NeoAIConnectionStore", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unsupported AI verification record format"])
        }
        return result
    }

    static func markVerified(_ platform: String, endpoint: String, connectorName: String,
                             at url: URL = file) throws {
        guard NeoAIPlatform.validID(platform),
              let parsed = URL(string: endpoint), parsed.scheme == "https",
              parsed.path == "/mcp", parsed.host != nil,
              !connectorName.isEmpty else {
            throw NSError(domain: "NeoAIConnectionStore", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid verified connector identity"])
        }
        guardLock.lock()
        defer { guardLock.unlock() }
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw NSError(domain: "NeoAIConnectionStore", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Refusing symlinked AI verification store"])
        }
        var document = try load(from: url) // Never overwrite malformed or newer saved data.
        document.verified[platform] = Evidence(endpointFingerprint: fingerprint(endpoint),
                                               connectorName: connectorName)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func isVerified(_ platform: String, endpoint: String, connectorName: String,
                           at url: URL = file) -> Bool {
        guard NeoAIPlatform.validID(platform),
              let evidence = try? load(from: url).verified[platform] else { return false }
        return evidence.endpointFingerprint == fingerprint(endpoint) &&
               evidence.connectorName == connectorName
    }

    /// The live menu must not claim connectivity for a disabled/changed tunnel.
    /// The previous proof remains on disk and can be read on later restarts.
    static func isVerified(_ platform: String) -> Bool {
        let deployment = NeoYDeploymentSettingsStore.load()
        guard deployment.tunnelMode != .off,
              let endpoint = deployment.publicMCPURL else { return false }
        return isVerified(platform, endpoint: endpoint,
                          connectorName: deployment.configuredAIConnectorName)
    }
}
