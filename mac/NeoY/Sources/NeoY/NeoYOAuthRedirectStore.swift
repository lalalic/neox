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
    struct Rule: Codable, Sendable {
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
    init(directory: URL) {
        file = directory.appendingPathComponent("oauth-redirects.json")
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
        if !doc.rules.contains(where: { $0.url == uri }) {
            guard doc.rules.count < 128 else { throw NeoYOAuthRedirectError.capacity }
            doc.rules.append(Self.custom(uri, rules: doc.rules))
            try write(doc)
        }
        return doc.rules.compactMap(\.url).sorted()
    }

    @discardableResult
    func remove(_ uriOrID: String) throws -> [String] {
        Self.fileLock.lock(); defer { Self.fileLock.unlock() }
        var doc = try read()
        let oldCount = doc.rules.count
        doc.rules.removeAll { $0.url == uriOrID || $0.id == uriOrID }
        if doc.rules.count != oldCount { try write(doc) }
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
        if !FileManager.default.fileExists(atPath: file.path) {
            let doc = try Self.defaults()
            try write(doc)
            return doc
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
            try write(Self.validate(doc))
            return doc
        }
        return try Self.validate(JSONDecoder().decode(Document.self, from: data))
    }

    private func write(_ doc: Document) throws {
        _ = try Self.validate(doc)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(doc).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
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
