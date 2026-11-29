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

    static func prepare() throws {
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
    }
}
