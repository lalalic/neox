import Foundation

/// Stable locations shared by the native NeoY services.
enum NeoYPaths {
    struct Layout {
        let home: URL
        let userHome: URL
        let migrated: Bool

        init(environment: [String: String] = ProcessInfo.processInfo.environment,
             userHome: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
            self.userHome = userHome
            let path = environment["NEO_HOME"] ?? userHome.appendingPathComponent(".neo").path
            guard path.hasPrefix("/") else { throw NeoWorkspaceConfiguration.Error.invalidConfiguration }
            home = URL(fileURLWithPath: path, isDirectory: true)
            let marker = home.appendingPathComponent("layout-v1")
            if try NeoWorkspaceConfiguration.canonicalConfigurationExists(at: marker) {
                let attributes = try FileManager.default.attributesOfItem(atPath: marker.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      attributes[.size] as? Int == 2,
                      try Data(contentsOf: marker) == Data("1\n".utf8) else {
                    throw NeoWorkspaceConfiguration.Error.invalidConfiguration
                }
                migrated = true
            } else {
                guard try !NeoWorkspaceConfiguration.canonicalConfigurationExists(
                    at: home.appendingPathComponent("state/layout-migration.json")) else {
                    throw NeoWorkspaceConfiguration.Error.invalidConfiguration
                }
                migrated = false
            }
        }

        func selected(_ canonical: String, _ legacy: String) -> URL {
            (migrated ? home : userHome).appendingPathComponent(migrated ? canonical : legacy, isDirectory: true)
        }
        var support: URL { selected("data/app", "Library/Application Support/NeoY") }
        var logs: URL { selected("logs", "Library/Logs/NeoY") }
        var serviceConfig: URL { selected("data/service-config", ".config/neo") }
        var handoff: URL { selected("state/app-handoff/inbox", ".neoy/inbox") }
    }

    // Invalid migration metadata must not cause writes to a stale legacy store.
    static let layout: Layout = {
        do { return try Layout() }
        catch { fatalError("Invalid Neo path layout: \(error.localizedDescription)") }
    }()
    static let supportDirectory = layout.support
    static let logsDirectory = layout.logs
    static let serviceConfigDirectory = layout.serviceConfig
    static let handoffDirectory = layout.handoff
    static let exports = supportDirectory.appendingPathComponent("exports", isDirectory: true)

    private static func validNeoAPIKey(_ file: URL) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
              let key = try? String(contentsOf: file, encoding: .utf8)
                  .trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return key.utf8.count == 64 && key.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    private static func configureManagedDecisionForRelay() {
        let fm = FileManager.default
        let credential = layout.home.appendingPathComponent("data/identity/api-key")
        let legacy = layout.home.appendingPathComponent("data/decision/service.token")
        // One-time, safe migration of the existing registered installation
        // credential. Never generate an unregistered key, replace an existing
        // identity, or copy a shared token into the app distribution.
        if !fm.fileExists(atPath: credential.path), validNeoAPIKey(legacy) {
            do {
                let dir = credential.deletingLastPathComponent()
                try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try fm.moveItem(at: legacy, to: credential)
            } catch {
                NSLog("Neo API key migration unavailable: %@", error.localizedDescription)
            }
        }
        guard validNeoAPIKey(credential) else { return }
        let dir = layout.userHome.appendingPathComponent(".agents-relay", isDirectory: true)
        let target = dir.appendingPathComponent("managed-decision.json")
        let data: [String: String] = [
            "endpoint": "https://api.qili2.com/decision/v1/decisions",
            "tokenFile": credential.path
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]) else { return }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if (try? Data(contentsOf: target)) != json {
                try json.write(to: target, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            }
        } catch {
            // Optional provider failure must not block native NeoY startup.
        }
    }

    static func prepare() throws {
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        // Neo owns optional managed inference configuration for its Relay
        // installation. Only a credential path is shared, never a model key.
        configureManagedDecisionForRelay()
    }
}
