import Foundation
import CryptoKit
import Security

// NeoY owns authentication and authorization; Dots receives only a scoped browser capability.
final class NeoPersonalBrowser: @unchecked Sendable {
    static let host = "my.neo.qili2.com"
    static let origin = "https://\(host)"
    static let cookieName = "__Host-NeoPersonal"
    static let lifetime: TimeInterval = 30 * 86400
    static let cookieEnvelope = 365 * 86400
    struct Policy: Codable, Sendable {
        var enabled: Bool
        var publicFiles: [String]
        var privateMounts: [String]
        var fileExposure: String? = nil
        var preservesPublicFiles: Bool { fileExposure == "existing-public" }
    }
    enum Files { case shared, ownerDownload, denied }
    private struct Session: Codable { let id: String; var expiry: TimeInterval }
    private struct Ledger: Codable { let secret: Data; var sessions: [Session] }
    private let root: URL
    private let otp: URL
    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private var tokens: Double = 6
    private var lastAttempt: TimeInterval = 0
    private var lastMobileIssue: TimeInterval?

    init(root: URL, otp: URL, now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.root = root; self.otp = otp; self.now = now
    }
    static func navigation(_ headers: [String: String]) -> Bool {
        headers["sec-fetch-mode"] == "navigate" && headers["sec-fetch-dest"] == "document"
    }
    static func canonicalFile(_ path: String) -> [String]? {
        guard let decoded = path.removingPercentEncoding,
              !decoded.contains("\\"), !decoded.contains("%"), !decoded.contains("?"), !decoded.contains("#"),
              !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        var segments = decoded.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if segments.count > 3 && segments.last?.isEmpty == true { segments.removeLast() }
        guard segments.count >= 3, segments[0].isEmpty,
              ["files", "public"].contains(segments[1]),
              !segments.dropFirst(2).contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return nil }
        return segments
    }
    static func fileAccess(path: String, policy: Policy, topLevel: Bool, signedIn: Bool) -> Files {
        guard let segments = canonicalFile(path) else { return .denied }
        let file = segments.dropFirst(2).joined(separator: "/")
        if policy.privateMounts.contains(segments[2]) {
            return topLevel && signedIn ? .ownerDownload : .denied
        }
        return segments[1] == "files" && policy.publicFiles.contains(file) ? .shared : .denied
    }
    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    static func loginTarget(_ value: String?, policy: Policy) -> String {
        if value == NeoMiniAppsPage.entry || value == NeoMiniAppsPage.alias { return NeoMiniAppsPage.entry }
        if let app = NeoMiniAppHost.loginTarget(value, home: NeoYPaths.layout.home) { return app }
        if value == "/dashboard/" || value == "/dashboard/index.html" { return "/dashboard/" }
        if value == NeoSpriteStudioLive.entry || value == NeoSpriteStudioLive.alias { return NeoSpriteStudioLive.entry }
        if value == RecordingPlanSite.entry || value == RecordingPlanSite.alias { return RecordingPlanSite.entry }
        if value == NeoStyleWorkshop.entry || value == NeoStyleWorkshop.alias { return NeoStyleWorkshop.entry }
        if value == DigitalHumanSite.entry || value == DigitalHumanSite.alias { return DigitalHumanSite.entry }
        if value == NeoSpriteStudioWeb.entry || value == NeoSpriteStudioWeb.entryWithoutSlash {
            return NeoSpriteStudioWeb.entry
        }
        if let value, value.hasPrefix("/dashboard/#/jel/"),
           let decoded=String(value.dropFirst("/dashboard/#/jel/".count)).removingPercentEncoding,
           let pipe=decoded.lastIndex(of:"|"),
           let safe=UnifiedGatewayRoute.dashboardHandoffDestination(repo:String(decoded[..<pipe]), id:String(decoded[decoded.index(after:pipe)...])) { return safe }
        guard let value, value.count <= 512,
              let segments = canonicalFile(value), segments[1] == "files",
              policy.privateMounts.contains(segments[2]) else { return "/dots" }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return segments.map { $0.addingPercentEncoding(withAllowedCharacters: safe) ?? "" }.joined(separator: "/")
    }
    static func loginLocation(_ target: String, retry: Bool = false) -> String {
        var u = URLComponents(); u.path = "/personal/login"
        u.queryItems = [URLQueryItem(name:"return", value:target)] + (retry ? [URLQueryItem(name:"retry", value:"1")] : [])
        return u.string ?? "/personal/login"
    }
    static func directory(root: URL, segments: [String]) -> Data? {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let relative = segments.dropFirst(3).joined(separator: "/")
        let directory = relative.isEmpty ? base : root.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        guard directory.path == base.path || directory.path.hasPrefix(base.path + "/"),
              let values = try? directory.resourceValues(forKeys: [.isDirectoryKey]), values.isDirectory == true,
              let items = try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let href = segments.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }.joined(separator: "/")
        let heading = escapeHTML(segments.last ?? "Files")
        let rows = items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.prefix(500).compactMap { item -> String? in
            guard let attr = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  attr.isSymbolicLink != true, attr.isDirectory == true || attr.isRegularFile == true,
                  let segment = item.lastPathComponent.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return "<li><a href=\"\(escapeHTML(href + "/" + segment))\">\(escapeHTML(item.lastPathComponent))</a></li>"
        }
        return Data(("<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>\(heading) · Neo Files</title><main><h1>\(heading)</h1><ul>" + rows.joined() + "</ul></main></html>").utf8)
    }
    private func safe(_ url: URL, type: FileAttributeType, mode: Int) -> Bool {
        guard let m = try? FileManager.default.attributesOfItem(atPath: url.path),
              m[.type] as? FileAttributeType == type, (m[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = m[.posixPermissions] as? NSNumber else { return false }
        return permissions.intValue == mode
    }
    private func read(_ url: URL, max: Int = 65536) -> Data? {
        guard safe(url, type: .typeRegular, mode: 0o600) else { return nil }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }; defer { close(fd) }
        var m = stat()
        guard fstat(fd, &m) == 0, m.st_uid == getuid(), m.st_mode & 0o777 == 0o600, m.st_mode & S_IFMT == S_IFREG,
              m.st_size >= 0, m.st_size <= max else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        return try? handle.read(upToCount: max + 1)
    }
    private func write<T: Encodable>(_ value: T, _ url: URL) -> Bool {
        guard let bytes = try? JSONEncoder().encode(value) else { return false }
        return writeBytes(bytes, url)
    }
    private func writeBytes(_ bytes: Data, _ url: URL) -> Bool {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".write-" + UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd); _ = unlink(temp.path) }
        do { try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes) }
        catch { return false }
        return fsync(fd) == 0 && rename(temp.path, url.path) == 0
    }
    func isConfigured() -> Bool {
        var metadata=stat()
        return lstat(root.path, &metadata) == 0 || errno != ENOENT
    }
    func policy() -> Policy? {
        guard safe(root, type: .typeDirectory, mode: 0o700),
              let bytes = read(root.appendingPathComponent("policy.json")),
              let p = try? JSONDecoder().decode(Policy.self, from: bytes), p.enabled else { return nil }
        return p
    }
    func bridgeKey() -> String? {
        guard let bytes = read(root.appendingPathComponent("dots-upstream.key")),
              let s = String(data: bytes, encoding: .utf8), Self.hexToken(s) else { return nil }
        return s
    }
    private func secret() -> Data? {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        return status == errSecSuccess ? bytes : nil
    }
    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
    private static func hexToken(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        return x.count == y.count && zip(x,y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    private func digest(_ s: String) -> String { Self.hex(SHA256.hash(data: Data(s.utf8))) }
    private func capability(_ id: String, _ ledger: Ledger, scope: String = "dots-v1") -> String {
        Self.hex(HMAC<SHA256>.authenticationCode(for: Data((scope + ":" + id).utf8), using: SymmetricKey(data: ledger.secret)))
    }
    private var ledgerURL: URL { root.appendingPathComponent("sessions.json") }
    private func load(create: Bool = false) -> Ledger? {
        if let data = read(ledgerURL), let ledger = try? JSONDecoder().decode(Ledger.self, from: data),
           ledger.secret.count == 32 { return ledger }
        guard create, !FileManager.default.fileExists(atPath: ledgerURL.path), let key = secret() else { return nil }
        return Ledger(secret: key, sessions: [])
    }
    private func cookieToken(_ header: String?) -> String? {
        let matching = (header ?? "").split(separator: ";").compactMap { value -> String? in
            let p = value.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            return p.count == 2 && p[0] == Self.cookieName ? String(p[1]) : nil
        }
        guard matching.count == 1, Self.hexToken(matching[0]) else { return nil }
        return matching[0]
    }
    static func cookie(_ token: String, clear: Bool = false) -> String {
        "\(cookieName)=\(clear ? "" : token); Path=/; Max-Age=\(clear ? 0 : cookieEnvelope); Secure; HttpOnly; SameSite=Lax"
    }
    struct Proof { let capability: String; let dashboardCSRF: String; let cookie: String? }
    func proof(cookie header: String?, refresh: Bool) -> Proof? {
        guard let token = cookieToken(header) else { return nil }
        return lock.withLock {
            guard var ledger = load(), let i = ledger.sessions.firstIndex(where: { Self.same($0.id, digest(token)) && $0.expiry > now() }) else { return nil }
            let renewal = refresh && ledger.sessions[i].expiry - now() < Self.lifetime - 3600
            if renewal {
                ledger.sessions[i].expiry = now() + Self.lifetime
                guard write(ledger, ledgerURL) else { return nil }
            }
            return Proof(capability: capability(ledger.sessions[i].id, ledger),
                         dashboardCSRF: capability(ledger.sessions[i].id, ledger, scope: "dashboard-v1"),
                         cookie: refresh ? Self.cookie(token) : nil)
        }
    }
    func validate(cap: String, revoke: Bool = false, active: Bool = false, scope: String = "dots-v1") -> Bool {
        guard Self.hexToken(cap) else { return false }
        return lock.withLock {
            guard var ledger = load(), let i = ledger.sessions.firstIndex(where: { $0.expiry > now() && Self.same(capability($0.id, ledger, scope: scope), cap) }) else { return false }
            if revoke { ledger.sessions.remove(at: i); return write(ledger, ledgerURL) }
            if active, ledger.sessions[i].expiry-now() < Self.lifetime-3600 {
                ledger.sessions[i].expiry=now()+Self.lifetime
                return write(ledger,ledgerURL)
            }
            return true
        }
    }
    private struct Code: Codable { let id: String; let expiresAt: Int64; var failures: Int; let mac: String }
    struct LocalCode {
        let digits: String
        let expiresAt: Date
    }

    /// Shares the Terminal issuer's private ticket format and lock. Callers
    /// are the desktop menu and the explicitly paired Mobile device route.
    func mintLocalCode(mobile: Bool = false) -> LocalCode? {
        lock.withLock {
            guard policy() != nil, safe(otp, type: .typeDirectory, mode: 0o700) else { return nil }
            let t = now()
            if mobile, let lastMobileIssue, t - lastMobileIssue < 3 { return nil }
            let codeLock = otp.appendingPathComponent(".code-lock")
            guard mkdir(codeLock.path, 0o700) == 0 else { return nil }
            defer { _ = rmdir(codeLock.path) }
            let pepper = otp.appendingPathComponent("dots-code-key")
            var info = stat()
            if lstat(pepper.path, &info) != 0 {
                guard errno == ENOENT, let bytes = secret(), writeBytes(Data(Self.hex(bytes).utf8), pepper) else { return nil }
            }
            guard let key = codeKey() else { return nil }
            let digits = String(format: "%06d", Int.random(in: 0..<1_000_000))
            let expiry = Int64(t * 1000) + 120_000
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            let record = Code(id: id, expiresAt: expiry, failures: 0, mac: Self.codeMAC(id: id, digits: digits, key: key))
            guard write(record, otp.appendingPathComponent("dots-once.json")) else { return nil }
            if mobile { lastMobileIssue = t }
            return LocalCode(digits: digits, expiresAt: Date(timeIntervalSince1970: Double(expiry) / 1000))
        }
    }

    private func codeKey() -> SymmetricKey? {
        guard let pepper = read(otp.appendingPathComponent("dots-code-key"), max: 64),
              let hex = String(data: pepper, encoding: .utf8), Self.hexToken(hex) else { return nil }
        let chars = Array(hex)
        let bytes = Data(stride(from: 0, to: 64, by: 2).compactMap { UInt8(String(chars[$0...($0+1)]), radix: 16) })
        return SymmetricKey(data: bytes)
    }

    private static func codeMAC(id: String, digits: String, key: SymmetricKey) -> String {
        hex(HMAC<SHA256>.authenticationCode(for: Data((id + ":" + digits).utf8), using: key))
    }

    func login(code: String) -> String? {
        lock.withLock {
            let t = now()
            tokens = min(6, tokens + max(0, t-lastAttempt) / 15); lastAttempt = t
            guard tokens >= 1 else { return nil }; tokens -= 1
            guard safe(otp, type: .typeDirectory, mode: 0o700) else { return nil }
            let codeLock = otp.appendingPathComponent(".code-lock")
            guard mkdir(codeLock.path, 0o700) == 0 else { return nil }; defer { _ = rmdir(codeLock.path) }
            let file = otp.appendingPathComponent("dots-once.json")
            guard let bytes = read(file), var v = try? JSONDecoder().decode(Code.self, from: bytes),
                  (0..<5).contains(v.failures), v.expiresAt > Int64(t * 1000),
                  v.expiresAt <= Int64(t * 1000 + 120_000), let key = codeKey() else { return nil }
            let mac = Self.codeMAC(id: v.id, digits: code, key: key)
            guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }), Self.same(mac, v.mac) else {
                v.failures += 1; _ = write(v, file); return nil
            }
            guard var ledger = load(create: true), let raw = secret(), unlink(file.path) == 0 else { return nil }
            let token = Self.hex(raw)
            ledger.sessions = Array(ledger.sessions.filter { $0.expiry > t }.suffix(7))
            ledger.sessions.append(Session(id: digest(token), expiry: t + Self.lifetime))
            guard write(ledger, ledgerURL) else { return nil }
            return Self.cookie(token)
        }
    }
}

enum NeoPersonalUpstream {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCache = nil
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    static func capability(_ headers: [String: String]) -> String? {
        guard let value = headers["authorization"], value.hasPrefix("Seat ") else { return nil }
        return String(value.dropFirst(5))
    }
}
