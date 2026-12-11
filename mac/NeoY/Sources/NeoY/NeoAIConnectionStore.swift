import CryptoKit
import Foundation

/// Platform verification belongs to one exact Neo MCP URL and connector name.
/// MCP verification remains authoritative. A separate endpoint-bound
/// display hint records an incomplete setup without inventing readiness.

enum NeoAIConnectionStore {
    private struct Evidence: Codable, Equatable {
        let endpointFingerprint: String
        let connectorName: String
        let verified: Bool
    }

    private struct SetupHint: Codable, Equatable {
        let endpointFingerprint: String
        let connectorName: String
        let state: String
    }

    private struct Document: Codable {
        let version: Int
        var verified: [String: Evidence]
        // Optional for backwards compatibility with existing version-2 files.
        var hints: [String: SetupHint]? = nil
        // Only providers with a previously successful MCP proof may be
        // repaired after a URL change. These fields do not grant access.
        var autoRecoveryPlatforms: [String]? = nil
        var autoRecoveryConnectorName: String? = nil
        var autoRecoveryAttempts: [String: String]? = nil
    }

    static let displayStates: Set<String> = [
        "not_verified", "authorization_required", "permissions_required",
        "verification_required", "connected"
    ]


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
        document.autoRecoveryPlatforms?.removeAll(where: { $0 == platform })
        document.autoRecoveryAttempts?.removeValue(forKey: platform)
        if document.hints != nil {
            document.hints?[platform] = SetupHint(endpointFingerprint: fingerprint(endpoint),
                connectorName: connectorName, state: "connected")
        }
        try save(document, at: url)
    }

    /// Store only an allowlisted status for the exact endpoint and provider.
    /// The website sees no endpoint, credentials or provider account details.
    static func recordSetupState(_ platform: String, endpoint: String,
                                 connectorName: String, state: String,
                                 at url: URL = file) throws {
        guard NeoAIPlatform.validID(platform), validBinding(endpoint, connectorName: connectorName),
              displayStates.contains(state) else {
            throw NSError(domain: "NeoAIConnectionStore", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid setup status binding"])
        }
        guardLock.lock()
        defer { guardLock.unlock() }
        var document = try load(from: url)
        var hints = document.hints ?? [:]
        hints[platform] = SetupHint(endpointFingerprint: fingerprint(endpoint),
            connectorName: connectorName, state: state)
        document.hints = hints
        // A fresh, exact readback showing disconnected OAuth or downgraded
        // permissions invalidates an older positive MCP proof.
        if ["authorization_required", "permissions_required"].contains(state),
           let old = document.verified[platform],
           old.endpointFingerprint == fingerprint(endpoint),
           old.connectorName == connectorName, old.verified {
            document.verified[platform] = Evidence(endpointFingerprint: old.endpointFingerprint,
                connectorName: old.connectorName, verified: false)
        }
        try save(document, at: url)
    }

    static func displayState(_ platform: String, endpoint: String,
                             connectorName: String, at url: URL = file) -> String {
        if isVerified(platform, endpoint: endpoint, connectorName: connectorName, at: url) {
            return "connected"
        }
        guard validBinding(endpoint, connectorName: connectorName),
              let hint = try? load(from: url).hints?[platform],
              hint.endpointFingerprint == fingerprint(endpoint),
              hint.connectorName == connectorName, displayStates.contains(hint.state) else {
            return "not_verified"
        }
        return hint.state == "connected" ? "verification_required" : hint.state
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
        // A renamed connector has no inherited authorization for account
        // writes. Invalidate verification but never auto-run setup for it.
        if document.autoRecoveryConnectorName != nil,
           document.autoRecoveryConnectorName != connectorName {
            document.autoRecoveryPlatforms = nil
            document.autoRecoveryAttempts = nil
            document.autoRecoveryConnectorName = nil
            changed = true
        }
        var candidates = Set(document.autoRecoveryPlatforms ?? [])
        for (platform, old) in document.verified {
            if old.endpointFingerprint != next || old.connectorName != connectorName {
                if old.verified, old.connectorName == connectorName,
                   old.endpointFingerprint != next, NeoAIPlatform.validID(platform) {
                    candidates.insert(platform)
                }
                document.verified[platform] = Evidence(endpointFingerprint: next,
                                                        connectorName: connectorName, verified: false)
                changed = true
            }
        }
        if !candidates.isEmpty {
            let sorted = candidates.sorted()
            if document.autoRecoveryPlatforms != sorted ||
                document.autoRecoveryConnectorName != connectorName {
                document.autoRecoveryPlatforms = sorted
                document.autoRecoveryConnectorName = connectorName
                changed = true
            }
        }
        if var hints = document.hints {
            let originalCount = hints.count
            hints = hints.filter { _, hint in
                hint.endpointFingerprint == next && hint.connectorName == connectorName
            }
            if hints.count != originalCount {
                document.hints = hints
                changed = true
            }
        }
        if changed { try save(document, at: url) }
    }

    /// Read only explicitly prior-verified, unverified connections. Never
    /// enroll a new platform or turn a stale proof into a success.
    static func pendingAutomaticRecovery(endpoint: String, connectorName: String,
                                         at url: URL = file) -> [String] {
        guard validBinding(endpoint, connectorName: connectorName) else { return [] }
        guardLock.lock()
        defer { guardLock.unlock() }
        guard let document = try? load(from: url),
              document.autoRecoveryConnectorName == connectorName else { return [] }
        let next = fingerprint(endpoint)
        return (document.autoRecoveryPlatforms ?? []).filter { platform in
            NeoAIPlatform.validID(platform) &&
            document.verified[platform] == Evidence(endpointFingerprint: next,
                connectorName: connectorName, verified: false) &&
            document.autoRecoveryAttempts?[platform] != next
        }.sorted()
    }

    /// Durable claim: a restart or duplicate Tunnel callback cannot open a
    /// second WebHelm setup session for the same platform and URL.
    static func claimAutomaticRecovery(_ platform: String, endpoint: String,
                                       connectorName: String, at url: URL = file) throws -> Bool {
        guard NeoAIPlatform.validID(platform), validBinding(endpoint, connectorName: connectorName) else {
            return false
        }
        guardLock.lock()
        defer { guardLock.unlock() }
        var document = try load(from: url)
        let next = fingerprint(endpoint)
        guard document.autoRecoveryConnectorName == connectorName,
              document.autoRecoveryPlatforms?.contains(platform) == true,
              document.verified[platform] == Evidence(endpointFingerprint: next,
                    connectorName: connectorName, verified: false),
              document.autoRecoveryAttempts?[platform] != next else { return false }
        var attempts = document.autoRecoveryAttempts ?? [:]
        attempts[platform] = next
        document.autoRecoveryAttempts = attempts
        try save(document, at: url)
        return true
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
