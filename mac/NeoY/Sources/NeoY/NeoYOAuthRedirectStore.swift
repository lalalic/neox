import Foundation

enum NeoYOAuthRedirectError: LocalizedError {
    case invalidURL, capacity, invalidConfiguration
    var errorDescription: String? {
        switch self {
        case .invalidURL: "OAuth callback must be an exact HTTPS URL with a DNS hostname and non-root path, without query, fragment, or wildcard"
        case .capacity: "OAuth callback rule limit (128) reached"
        case .invalidConfiguration: "Invalid OAuth callback configuration; refusing to use it"
        }
    }
}

/// The resource is only an initial seed; the persisted document is authoritative.
struct NeoYOAuthRedirectStore: Sendable {
    struct Rule: Codable, Sendable, Equatable {
        let id: String
        var url: String? = nil
        var origin: String? = nil
        var pathPattern: String? = nil
        var portRange: [Int]? = nil
        var setupProvider: String? = nil
        var getNavigation: Bool? = nil
        var consentOrigin: Bool? = nil

        var valid: Bool {
            guard !id.isEmpty, id.count <= 2056 else { return false }
            if let url {
                return origin == nil && pathPattern == nil && portRange == nil
                    && NeoYOAuthRedirectStore.validExact(url)
            }
            guard let origin, let pathPattern, pathPattern.hasPrefix("/"), pathPattern.count <= 512,
                  (try? NSRegularExpression(pattern: pathPattern)) != nil else { return false }
            if origin == "http://127.0.0.1" {
                guard let portRange, portRange.count == 2,
                      1024 <= portRange[0], portRange[0] <= portRange[1], portRange[1] <= 65535 else { return false }
                return setupProvider == nil && consentOrigin != true && getNavigation != true
            }
            return portRange == nil && consentOrigin != true
                && NeoYOAuthRedirectStore.validExact(origin + "/callback")
                && URLComponents(string: origin)?.path == ""
        }

        func matches(_ value: String) -> Bool {
            if let url { return value == url }
            guard let origin, let pathPattern,
                  value.count <= 2048,
                  let uri = URLComponents(string: value), uri.string == value,
                  uri.user == nil, uri.password == nil, uri.query == nil, uri.fragment == nil else { return false }
            let prefix: String
            if let portRange {
                guard let port = uri.port, portRange[0]...portRange[1] ~= port else { return false }
                prefix = origin + ":" + String(port)
            } else {
                guard uri.port == nil, NeoYOAuthRedirectStore.validExact(value) else { return false }
                prefix = origin
            }
            // Match the raw canonical authority and complete encoded path, not a decoded or normalized alias.
            let path = uri.percentEncodedPath
            guard value == prefix + path else { return false }
            let range = NSRange(path.startIndex..<path.endIndex, in: path)
            guard let regex = try? NSRegularExpression(pattern: pathPattern) else { return false }
            return regex.firstMatch(in: path, range: range)?.range == range
        }
    }

    private struct Document: Codable {
        var version = 2
        var rules: [Rule]
    }
    private struct Legacy: Decodable {
        let version: Int
        let redirects: [String]
    }

    private static let fileLock = NSLock()
    private let file: URL
    private let configurationHome: URL
    init(directory: URL) {
        file = directory.appendingPathComponent("oauth-redirects.json")
        // An explicit isolated data directory (fixtures) has its own config.
        configurationHome = directory.standardizedFileURL == NeoYPaths.supportDirectory.standardizedFileURL
            ? NeoYPaths.layout.home : directory
    }

    func rules() throws -> [Rule] {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        return try read().rules
    }

    func list() throws -> [String] { try rules().compactMap(\.url).sorted() }

    func consentOrigins() throws -> [String] {
        try rules().filter { $0.consentOrigin == true }.compactMap(\.url)
    }

    func allows(_ value: String) -> Bool {
        (try? rules().contains { $0.matches(value) }) == true
    }

    func usesGETNavigation(_ value: String) -> Bool {
        (try? rules().contains { $0.getNavigation == true && $0.matches(value) }) == true
    }

    func setupRedirect(provider: String, requested: String?) -> String? {
        guard let rules = try? rules() else { return nil }
        let eligible = rules.filter { $0.setupProvider == provider }
        if let requested {
            return eligible.contains { $0.url == nil && $0.matches(requested) } ? requested : nil
        }
        let exact = eligible.compactMap(\.url)
        return exact.count == 1 ? exact[0] : nil
    }

    @discardableResult
    func add(_ uri: String) throws -> [String] {
        guard Self.validExact(uri) else { throw NeoYOAuthRedirectError.invalidURL }
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        var doc = try read()
        let previous = doc.rules
        if !doc.rules.contains(where: { $0.url == uri }) {
            guard doc.rules.count < 128 else { throw NeoYOAuthRedirectError.capacity }
            doc.rules.append(Self.custom(uri, rules: doc.rules))
            try replace(expected: previous, document: doc)
        }
        return doc.rules.compactMap(\.url).sorted()
    }

    @discardableResult
    func remove(_ uriOrID: String) throws -> [String] {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        var doc = try read()
        let previous = doc.rules
        doc.rules.removeAll { $0.url == uriOrID || $0.id == uriOrID }
        if doc.rules != previous { try replace(expected: previous, document: doc) }
        return doc.rules.compactMap(\.url).sorted()
    }

    private static func custom(_ uri: String, rules: [Rule]) -> Rule {
        Rule(id: "custom:" + uri, url: uri,
             getNavigation: rules.contains { $0.getNavigation == true && $0.matches(uri) },
             consentOrigin: true)
    }

    private static func defaults() throws -> Document {
        guard let url = Bundle.main.url(forResource: "OAuthRedirectDefaults", withExtension: "json") else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        return try validate(JSONDecoder().decode(Document.self, from: Data(contentsOf: url)))
    }

    private static func validate(_ doc: Document) throws -> Document {
        guard doc.version == 2, doc.rules.count <= 128,
              Set(doc.rules.map(\.id)).count == doc.rules.count,
              Set(doc.rules.compactMap(\.url)).count == doc.rules.compactMap(\.url).count,
              doc.rules.allSatisfy(\.valid) else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        return doc
    }

    private func read() throws -> Document {
        if let rules = try sharedRules() {
            let doc = try Self.validate(Document(rules: rules))
            retireLegacy()
            return doc
        }
        // Only an absent callback section permits migration or default seeding.
        // An invalid TOML, unsupported helper or explicit empty array never does.
        let doc = try readLegacy()
        try replace(expected: nil, document: doc)
        retireLegacy()
        return doc
    }

    private func readLegacy() throws -> Document {
        guard try NeoWorkspaceConfiguration.canonicalConfigurationExists(at: file) else {
            return try Self.defaults()
        }
        let data = try Data(contentsOf: file)
        if let legacy = try? JSONDecoder().decode(Legacy.self, from: data), legacy.version == 1 {
            guard legacy.redirects.count <= 64, Set(legacy.redirects).count == legacy.redirects.count,
                  legacy.redirects.allSatisfy(Self.validExact) else {
                throw NeoYOAuthRedirectError.invalidConfiguration
            }
            var doc = try Self.defaults()
            for uri in legacy.redirects {
                if let index = doc.rules.firstIndex(where: { $0.url == uri }) {
                    doc.rules[index].consentOrigin = true
                } else {
                    doc.rules.append(Self.custom(uri, rules: doc.rules))
                }
            }
            return try Self.validate(doc)
        }
        return try Self.validate(JSONDecoder().decode(Document.self, from: data))
    }

    private func retireLegacy() {
        // Preserve source bytes for a deliberate old-app rollback, but never
        // use the archived file as a configuration source.
        let archive = file.appendingPathExtension("migrated")
        guard FileManager.default.fileExists(atPath: file.path),
              !FileManager.default.fileExists(atPath: archive.path) else { return }
        do { try FileManager.default.moveItem(at: file, to: archive) }
        catch { NSLog("Neo OAuth legacy backup could not be retired") }
    }

    private func sharedCommand(_ args: [String]) throws -> Data {
        guard let executable = NeoCLISetup.cliPath() else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        var environment = ProcessInfo.processInfo.environment
        environment["NEO_HOME"] = configurationHome.path
        let result = try NeoCLISetup.runCLI(executable: executable,
            arguments: ["config", "oauth-callbacks"] + args, environment: environment)
        guard result.status == 0 else { throw NeoYOAuthRedirectError.invalidConfiguration }
        return Data(result.stdout.utf8)
    }

    private func decodeShared(_ data: Data) throws -> [Rule]? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Rule]?.self, from: data)
    }

    private func sharedRules() throws -> [Rule]? {
        try decodeShared(sharedCommand(["get"]))
    }

    private struct Change: Encodable {
        let expected: [Rule]?
        let replacement: [Rule]
    }

    private func replace(expected: [Rule]?, document: Document) throws {
        let doc = try Self.validate(document)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("neo-callback-change-\(UUID())")
        guard FileManager.default.createFile(atPath: input.path,
            contents: try encoder.encode(Change(expected: expected, replacement: doc.rules)),
            attributes: [.posixPermissions: 0o600]) else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        defer { try? FileManager.default.removeItem(at: input) }
        guard try decodeShared(sharedCommand(["replace", input.path])) == doc.rules else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
    }

    static func validExact(_ value: String) -> Bool {
        guard value.count <= 2048, let uri = URLComponents(string: value), uri.string == value,
              uri.scheme == "https", let host = uri.host, uri.port == nil,
              uri.user == nil, uri.password == nil, uri.query == nil, uri.fragment == nil,
              !uri.path.isEmpty, uri.path != "/", !uri.path.hasPrefix("//") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ label in
            label.count >= 1 && label.count <= 63 && label.first != "-" && label.last != "-" &&
            label.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-").contains($0) }
        }) else { return false }
        return true
    }
}
