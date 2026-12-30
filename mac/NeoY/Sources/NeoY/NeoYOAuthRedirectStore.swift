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

/// Shipped defaults and user overrides are resolved at the existing OAuth trust boundary.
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
        return try read().document.rules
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
        let snapshot = try read()
        var doc = snapshot.document
        if !doc.rules.contains(where: { $0.url == uri }) {
            guard doc.rules.count < 128 else { throw NeoYOAuthRedirectError.capacity }
            doc.rules.append(Self.custom(uri, rules: doc.rules))
            try replace(expected: snapshot.policy, document: doc)
        }
        return doc.rules.compactMap(\.url).sorted()
    }

    @discardableResult
    func remove(_ uriOrID: String) throws -> [String] {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        let snapshot = try read()
        var doc = snapshot.document
        let previous = doc.rules
        doc.rules.removeAll { $0.url == uriOrID || $0.id == uriOrID }
        if doc.rules != previous { try replace(expected: snapshot.policy, document: doc) }
        return doc.rules.compactMap(\.url).sorted()
    }

    private static func custom(_ uri: String, rules: [Rule]) -> Rule {
        Rule(id: "custom:" + uri, url: uri,
             getNavigation: rules.contains { $0.getNavigation == true && $0.matches(uri) },
             consentOrigin: true)
    }

    private struct Policy: Codable, Equatable {
        let defaults: [Rule]
        let legacy: [Rule]?
        let overrides: [Rule]?
        let disabled: [String]?

        func effective() throws -> Document {
            _ = try NeoYOAuthRedirectStore.validate(Document(rules: defaults))
            if let legacy {
                guard overrides == nil, disabled == nil else { throw NeoYOAuthRedirectError.invalidConfiguration }
                return try NeoYOAuthRedirectStore.validate(Document(rules: legacy))
            }
            let custom = overrides ?? []
            let blocked = disabled ?? []
            _ = try NeoYOAuthRedirectStore.validate(Document(rules: custom))
            guard blocked.count <= 128, Set(blocked).count == blocked.count,
                  blocked.allSatisfy({ !$0.isEmpty && $0.count <= 2056 }),
                  Set(blocked).isDisjoint(with: custom.map(\.id)) else {
                throw NeoYOAuthRedirectError.invalidConfiguration
            }
            let shadowed = Set(blocked + custom.map(\.id))
            return try NeoYOAuthRedirectStore.validate(Document(rules:
                defaults.filter { !shadowed.contains($0.id) } + custom))
        }
    }

    func ruleSources() throws -> (rules: [Rule], sources: [String: String]) {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        let snapshot = try read()
        let defaults = snapshot.policy.defaults
        let sources = Dictionary(uniqueKeysWithValues: snapshot.document.rules.map { rule in
            let isOverride = snapshot.policy.overrides?.contains(where: { $0.id == rule.id }) == true
            let source = defaults.contains(rule) && !isOverride ? "builtin" :
                (defaults.contains { $0.id == rule.id } ? "override" : "custom")
            return (rule.id, source)
        })
        return (snapshot.document.rules, sources)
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

    private func read() throws -> (document: Document, policy: Policy) {
        let policy = try sharedPolicy()
        let effective = try policy.effective()
        if policy.legacy != nil {
            let updated = try replace(expected: policy, document: effective)
            retireLegacy()
            return (try updated.effective(), updated)
        }
        // Only a genuinely absent policy permits import of an active legacy JSON.
        // A migrated archive is never a source; a clean install reads defaults
        // without writing them into the user's config.
        if policy.overrides == nil, policy.disabled == nil,
           try NeoWorkspaceConfiguration.canonicalConfigurationExists(at: file) {
            let doc = try readLegacy(defaults: policy.defaults)
            let updated = try replace(expected: policy, document: doc)
            retireLegacy()
            return (try updated.effective(), updated)
        }
        retireLegacy()
        return (effective, policy)
    }

    private func readLegacy(defaults: [Rule]) throws -> Document {
        let data = try Data(contentsOf: file)
        if let legacy = try? JSONDecoder().decode(Legacy.self, from: data), legacy.version == 1 {
            guard legacy.redirects.count <= 64, Set(legacy.redirects).count == legacy.redirects.count,
                  legacy.redirects.allSatisfy(Self.validExact) else {
                throw NeoYOAuthRedirectError.invalidConfiguration
            }
            var doc = try Self.validate(Document(rules: defaults))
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

    private func decodeShared(_ data: Data) throws -> Policy {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Policy.self, from: data)
    }

    private func sharedPolicy() throws -> Policy {
        try decodeShared(sharedCommand(["policy"]))
    }

    private struct Change: Encodable {
        let expected: Policy
        let overrides: [Rule]
        let disabled: [String]
    }

    @discardableResult
    private func replace(expected: Policy, document: Document) throws -> Policy {
        let doc = try Self.validate(document)
        let ids = Set(doc.rules.map(\.id))
        let defaultIDs = Set(expected.defaults.map(\.id))
        let overrides = doc.rules.filter { rule in
            !expected.defaults.contains(rule) || expected.overrides?.contains(rule) == true
        }
        // Preserve disabled IDs from past releases, even if the current
        // release no longer ships those IDs.
        let disabled = Set(expected.defaults.map(\.id).filter { !ids.contains($0) })
            .union((expected.disabled ?? []).filter { !defaultIDs.contains($0) && !ids.contains($0) })
            .sorted()
        let proposed = Policy(defaults: expected.defaults, legacy: nil,
                              overrides: overrides, disabled: disabled)
        let resolved = try proposed.effective()
        guard Set(resolved.rules.map(\.id)) == ids,
              resolved.rules.allSatisfy({ doc.rules.contains($0) }) else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("neo-callback-change-\(UUID())")
        guard FileManager.default.createFile(atPath: input.path,
            contents: try encoder.encode(Change(expected: expected, overrides: overrides, disabled: disabled)),
            attributes: [.posixPermissions: 0o600]) else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        defer { try? FileManager.default.removeItem(at: input) }
        let updated = try decodeShared(sharedCommand(["policy-replace", input.path]))
        guard updated.legacy == nil, updated.defaults == expected.defaults,
              updated.overrides ?? [] == overrides, updated.disabled ?? [] == disabled,
              try updated.effective().rules == resolved.rules else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        return updated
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
