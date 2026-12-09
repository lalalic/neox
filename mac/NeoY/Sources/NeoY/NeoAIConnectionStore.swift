import CryptoKit
import Foundation

/// Platform verification belongs to one exact Neo MCP URL and connector name.
/// Exactly two visible states: verified or not. No OAuth credentials or
/// intermediate connector state is persisted.
enum NeoAIConnectionStore {
    private struct Evidence: Codable, Equatable {
        let endpointFingerprint: String
        let connectorName: String
        let verified: Bool
    }

    private struct Document: Codable {
        let version: Int
        var verified: [String: Evidence]
    }

    private struct LegacyEvidence: Codable {
        let endpointFingerprint: String
        let connectorName: String
    }

    private struct LegacyDocument: Codable {
        let version: Int
        let verified: [String: LegacyEvidence]
    }

    private static let guardLock = NSLock()
    static var file: URL { NeoYPaths.supportDirectory.appendingPathComponent("verified-ai-connections.json") }

    private static func fingerprint(_ endpoint: String) -> String {
        SHA256.hash(data: Data(endpoint.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func validBinding(_ endpoint: String, connectorName: String) -> Bool {
        guard let parsed = URL(string: endpoint), parsed.scheme == "https",
              parsed.path == "/mcp", parsed.host != nil, parsed.port == nil,
              parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil,
              parsed.absoluteString == endpoint else { return false }
        return !connectorName.isEmpty
    }

    private static func load(from url: URL) throws -> Document {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Document(version: 2, verified: [:])
        }
        let data = try Data(contentsOf: url)
        if let document = try? JSONDecoder().decode(Document.self, from: data),
           document.version == 2 { return document }
        // Upgrade the 2.3.20 proof file without inventing any new successes.
        if let old = try? JSONDecoder().decode(LegacyDocument.self, from: data),
           old.version == 1 {
            return Document(version: 2, verified: old.verified.mapValues {
                Evidence(endpointFingerprint: $0.endpointFingerprint,
                         connectorName: $0.connectorName, verified: true)
            })
        }
        throw NSError(domain: "NeoAIConnectionStore", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Unsupported AI verification record format"])
    }

    private static func save(_ document: Document, at url: URL) throws {
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw NSError(domain: "NeoAIConnectionStore", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Refusing symlinked AI verification store"])
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func markVerified(_ platform: String, endpoint: String, connectorName: String,
                             at url: URL = file) throws {
        guard NeoAIPlatform.validID(platform), validBinding(endpoint, connectorName: connectorName) else {
            throw NSError(domain: "NeoAIConnectionStore", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid verified connector identity"])
        }
        guardLock.lock()
        defer { guardLock.unlock() }
        var document = try load(from: url) // Malformed/newer data must never be overwritten.
        document.verified[platform] = Evidence(endpointFingerprint: fingerprint(endpoint),
                                               connectorName: connectorName, verified: true)
        try save(document, at: url)
    }

    /// When Neo's MCP URL rotates, rebind existing provider records to the new
    /// URL in the same atomic write and invalidate old proofs. A provider can
    /// regain 'verified' only after a successful remote tool call at the new URL.
    /// Do not create false records for platforms the user has never connected.
    static func rebind(to endpoint: String, connectorName: String,
                       at url: URL = file) throws {
        guard validBinding(endpoint, connectorName: connectorName) else {
            throw NSError(domain: "NeoAIConnectionStore", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid Neo MCP URL"])
        }
        guardLock.lock()
        defer { guardLock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var document = try load(from: url)
        let next = fingerprint(endpoint)
        var changed = document.version != 2
        for (platform, old) in document.verified {
            if old.endpointFingerprint != next || old.connectorName != connectorName {
                document.verified[platform] = Evidence(endpointFingerprint: next,
                                                        connectorName: connectorName, verified: false)
                changed = true
            }
        }
        if changed { try save(document, at: url) }
    }

    static func isVerified(_ platform: String, endpoint: String, connectorName: String,
                           at url: URL = file) -> Bool {
        guard NeoAIPlatform.validID(platform), validBinding(endpoint, connectorName: connectorName),
              let evidence = try? load(from: url).verified[platform] else { return false }
        return evidence.verified && evidence.endpointFingerprint == fingerprint(endpoint) &&
               evidence.connectorName == connectorName
    }

    /// A disabled/changed tunnel can never inherit an obsolete verification.
    static func isVerified(_ platform: String) -> Bool {
        let deployment = NeoYDeploymentSettingsStore.load()
        guard deployment.tunnelMode != .off,
              let endpoint = deployment.publicMCPURL else { return false }
        return isVerified(platform, endpoint: endpoint,
                          connectorName: deployment.effectiveAIConnectorName(endpoint: endpoint))
    }
}
