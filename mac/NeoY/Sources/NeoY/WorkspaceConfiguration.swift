import Foundation

/// One user-controlled Neo Projects root. Harness installation is app-managed.
struct NeoWorkspaceConfiguration: Codable, Equatable {
    static let currentSchemaVersion = 1
    static var defaultNeoRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Workspace", isDirectory: true)
            .standardizedFileURL
    }
    static var configurationURL: URL {
        if let override = ProcessInfo.processInfo.environment["NEO_WORKSPACE_CONFIG"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/neo/workspace.json")
    }

    let schemaVersion: Int
    let neoRoot: String

    /// During coordinated rollout the legacy file remains authoritative until
    /// an explicit migration creates the shared TOML. After that point only
    /// the native Rust config manager is allowed to read/write the workspace.
    static func sharedConfigurationURL(environment: [String: String] = ProcessInfo.processInfo.environment,
                                       home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let root = environment["NEO_HOME"] ?? home.appendingPathComponent(".neo", isDirectory: true).path
        guard root.hasPrefix("/") else { throw Error.invalidConfiguration }
        return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent("config.toml")
    }

    private static func usesSharedConfiguration(_ file: URL?) throws -> Bool {
        guard file == nil else { return false }
        return try canonicalConfigurationExists(at: sharedConfigurationURL())
    }

    static func canonicalConfigurationExists(at url: URL) throws -> Bool {
        // A dangling symbolic link is an invalid canonical configuration,
        // not permission to fall back to a stale legacy file.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            return true
        }
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
            return false
        }
    }

    static func sharedCommand(_ arguments: [String], executable: URL? = NeoCLISetup.cliPath(),
                              environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Self {
        guard let executable else { throw Error.sharedManagerUnavailable }
        let result = try NeoCLISetup.runCLI(executable: executable, arguments: ["config"] + arguments,
                                            environment: environment)
        guard result.status == 0 else { throw Error.sharedManagerUnavailable }
        let config = try JSONDecoder().decode(Self.self, from: Data(result.stdout.utf8))
        // Foundation may shorten /private/var to /var; the Rust manager
        // owns canonicalization. Validate existence without comparing spellings.
        guard config.schemaVersion == currentSchemaVersion else { throw Error.invalidConfiguration }
        _ = try validate(config.neoRoot)
        return config
    }

    static func validate(_ input: String, fileManager: FileManager = .default) throws -> String {
        let expanded = (input as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw Error.notAbsolute }
        let url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Error.notDirectory
        }
        return url.path
    }

    static func load(from requestedFile: URL? = nil) throws -> Self {
        if try usesSharedConfiguration(requestedFile) {
            return try sharedCommand(["workspace"])
        }
        let file = requestedFile ?? configurationURL
        let data = try Data(contentsOf: file)
        // Fail closed rather than silently accepting a different or obsolete root schema.
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys) == Set(["schemaVersion", "neoRoot"]) else { throw Error.invalidConfiguration }
        let config = try JSONDecoder().decode(Self.self, from: data)
        guard config.schemaVersion == currentSchemaVersion,
              try validate(config.neoRoot) == config.neoRoot else { throw Error.invalidConfiguration }
        return config
    }

    static func save(neoRoot: String, to requestedFile: URL? = nil) throws -> Self {
        let validRoot = try validate(neoRoot)
        if try usesSharedConfiguration(requestedFile) {
            let saved = try sharedCommand(["set", "workspace.neoRoot", validRoot])
            guard try validate(saved.neoRoot) == validRoot else { throw Error.readbackMismatch }
            return saved
        }
        let file = requestedFile ?? configurationURL
        let config = Self(schemaVersion: currentSchemaVersion, neoRoot: validRoot)
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder.sorted.encode(config)
        try data.write(to: file, options: .atomic)
        let readBack = try load(from: file)
        guard readBack == config else { throw Error.readbackMismatch }
        return readBack
    }

    /// One-time schema conversion on app upgrade, not a legacy project resolver.
    /// Preserve the effective previously selected Projects Root instead of
    /// silently resetting users to the default directory.
    private static func migrateSavedRootIfNeeded(at file: URL) throws {
        let data = try Data(contentsOf: file)
        guard let source = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Error.invalidConfiguration
        }
        if Set(source.keys) == Set(["schemaVersion", "neoRoot"]) { return }
        let keys = Set(source.keys)
        guard (source["schemaVersion"] as? Int) == currentSchemaVersion,
              (keys == Set(["schemaVersion", "workspaceRoot"]) ||
               keys == Set(["schemaVersion", "workspaceRoot", "projectsRoot"])),
              let oldWorkspace = source["workspaceRoot"] as? String else {
            throw Error.invalidConfiguration
        }
        if keys.contains("projectsRoot") && !(source["projectsRoot"] is String) {
            throw Error.invalidConfiguration
        }
        // Old workspaceRoot was the *parent* of the effective Neo Projects
        // directory, not the directory itself. Keep its /neo child on upgrade.
        // An explicitly saved projectsRoot already denoted the Project root.
        let selected: String
        if let previousProjectsRoot = source["projectsRoot"] as? String {
            selected = previousProjectsRoot
        } else {
            let parent = try validate(oldWorkspace)
            let previousNeoRoot = URL(fileURLWithPath: parent, isDirectory: true)
                .appendingPathComponent("neo", isDirectory: true)
            try FileManager.default.createDirectory(at: previousNeoRoot, withIntermediateDirectories: true)
            selected = previousNeoRoot.path
        }
        _ = try save(neoRoot: selected, to: file)
    }

    /// Preserve an existing Neo Root; fresh users get ~/Workspace.
    @discardableResult
    static func prepareIfNeeded(fileManager: FileManager = .default,
                                at requestedFile: URL? = nil) throws -> Self {
        if try usesSharedConfiguration(requestedFile) {
            return try sharedCommand(["workspace"])
        }
        let file = requestedFile ?? configurationURL
        if !fileManager.fileExists(atPath: file.path) {
            try fileManager.createDirectory(at: defaultNeoRoot, withIntermediateDirectories: true)
            _ = try save(neoRoot: defaultNeoRoot.path, to: file)
        } else {
            try migrateSavedRootIfNeeded(at: file)
        }
        let saved = try load(from: file)
        try fileManager.createDirectory(atPath: saved.neoRoot, withIntermediateDirectories: true)
        return saved
    }

    enum Error: LocalizedError {
        case notAbsolute, notDirectory, invalidConfiguration, readbackMismatch, sharedManagerUnavailable
        var errorDescription: String? {
            switch self {
            case .notAbsolute: "Choose an absolute directory path."
            case .notDirectory: "The Neo Root must be an existing directory."
            case .invalidConfiguration: "The saved Neo Root configuration is invalid."
            case .readbackMismatch: "The saved Neo Root did not match the applied value."
            case .sharedManagerUnavailable: "The shared Neo config manager could not read or apply the configuration."
            }
        }
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}
