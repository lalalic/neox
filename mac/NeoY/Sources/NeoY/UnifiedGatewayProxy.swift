import Foundation
import Network
import Security
import CryptoKit

/// Neo Core is the sole authenticated HTTPS edge for these loopback services.
/// This component only authorizes methods/paths and streams bytes. It does not
/// implement Relay jobs or Orchestrator business logic.
enum UnifiedGatewayRoute {
    struct Target: Equatable {
        let port: Int
        let path: String
        let requiresModelToken: Bool
        let streaming: Bool
        /// Bearer callers may read it only as a master or enrolled device (Job history).
        var historyOnly = false
        /// Always needs browser CSRF, even with a valid device Bearer.
        var csrfAlways = false
    }

    /// A browser ticket may target only a validated Job link on the dashboard
    /// mount. Never accept arbitrary return URLs or paths from the client.
    static func dashboardHandoffDestination(repo: String?, id: String?,
                                            mount: GatewayMount? = GatewayMountRegistry.shared.current) -> String? {
        if repo == nil && id == nil { return GatewayMount.uiPrefix }
        guard let repo, let id, repo.utf8.count <= 200, let link = mount?.jobLink,
              repo.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}(/[A-Za-z0-9][A-Za-z0-9._-]{0,99}){0,3}$"#, options: .regularExpression) != nil,
              id.range(of: #"^[A-Za-z0-9_.-]{1,100}$"#, options: .regularExpression) != nil,
              let scope = (repo + "|" + id).addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) else { return nil }
        return link.replacingOccurrences(of: "{scope}", with: scope)
    }

    private static let orchestratorMethods: [String: String] = [
        "messages": "POST", "events": "GET", "pending": "GET",
        "ack": "POST", "attachments": "POST", "health": "GET",
        "apns": "GET"
    ]

    /// An unauthenticated HTML navigation must show the sign-in page instead
    /// of returning a blank 401 body. Never redirect API, assets or Bearer callers.
    static func needsDashboardLogin(method: String, path: String,
                                    browserAuthorized: Bool, bearerAuthorized: Bool) -> Bool {
        method == "GET" && !browserAuthorized && !bearerAuthorized &&
            (path == GatewayMount.uiPrefix || path == GatewayMount.uiPrefix + "index.html")
    }

    /// Dashboard and Relay-namespace routes come only from the mounted
    /// service's own route list; Neo's own routes stay here.
    static func match(method: String, path: String, browserAuthorized: Bool, bearerAuthorized: Bool,
                      mount: GatewayMount? = GatewayMountRegistry.shared.current) -> Target? {
        guard !path.contains("%"), !path.contains(".."), !path.contains("//"),
              method == method.uppercased() else { return nil }
        if path.hasPrefix(GatewayMount.uiPrefix) {
            guard browserAuthorized, method == "GET", let mount else { return nil }
            let asset = String(path.dropFirst(GatewayMount.uiPrefix.count))
            guard mount.assets.contains(asset) else { return nil }
            return Target(port: mount.port, path: asset.isEmpty ? mount.uiUpstream : mount.uiUpstream + asset,
                          requiresModelToken: false, streaming: false)
        }
        if path == GatewayMount.eventsPath {
            guard browserAuthorized, method == "GET", let mount, let upstream = mount.eventsUpstream else { return nil }
            return Target(port: mount.port, path: upstream, requiresModelToken: false, streaming: true)
        }
        if path.hasPrefix(GatewayMount.apiPrefix) {
            guard let mount else { return nil }
            let name = String(path.dropFirst(GatewayMount.apiPrefix.count))
            if browserAuthorized && mount.browser[method]?.contains(name) == true {
                return Target(port: mount.port, path: mount.apiUpstream + name, requiresModelToken: false,
                              streaming: mount.streaming.contains(name), csrfAlways: mount.csrfAlways.contains(name))
            }
            if bearerAuthorized && mount.bearer[method]?.contains(name) == true {
                let history = mount.historyOnly.contains(name)
                return Target(port: mount.port, path: mount.apiUpstream + (mount.bearerRewrite[name] ?? name),
                              requiresModelToken: false, streaming: mount.streaming.contains(name),
                              historyOnly: history, csrfAlways: mount.csrfAlways.contains(name))
            }
            return nil
        }
        // Personal Responses API uses the existing Neo bearer and private Models hop.
        // Never expose arbitrary /neo-model paths, methods or browser cookies.
        if bearerAuthorized && method == "POST" && path == "/neo-model/v1/responses" {
            return Target(port: 8769, path: path, requiresModelToken: true, streaming: true)
        }
        if bearerAuthorized && path.hasPrefix("/orchestrator-chat/") {
            let name=String(path.dropFirst("/orchestrator-chat/".count))
            guard orchestratorMethods[name] == method else { return nil }
            return Target(port: 8769, path: path, requiresModelToken: true, streaming: name == "events")
        }
        return nil
    }
}

enum UnifiedGatewayMobileHistory {
    static func isMasterOwnerBearer(_ bearer: String?, masterToken: String?) -> Bool {
        guard let bearer, !bearer.isEmpty, let masterToken, !masterToken.isEmpty else { return false }
        return bearer == masterToken
    }

    static func canReadCanonicalHistory(_ bearer: String?, masterToken: String?,
                                        enrolledMobile: Bool) -> Bool {
        isMasterOwnerBearer(bearer, masterToken: masterToken) ||
            (bearer?.isEmpty == false && enrolledMobile)
    }

}

/// Cookie authentication is never inferred from an MCP token in the URL.
/// Secure, HttpOnly, SameSite=Strict browser sessions are separate from mobile Bearer auth.
final class UnifiedGatewayBrowserSessions: @unchecked Sendable {
    typealias Principal = NeoYOAuthService.BrowserPrincipal
    private struct Session: Codable { let csrf: String; let principal: Principal }
    private struct Ticket { let principal: Principal; let expires: Date }
    private struct Store: Codable { let epoch: String; let entries: [String: Session] }
    private let lock=NSLock()
    private var entries: [String: Session] = [:]
    private var tickets: [String: Ticket] = [:]
    private var stateURL: URL?
    private var epoch = ""

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private static func secret() -> String {
        var bytes=[UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return UUID().uuidString + UUID().uuidString
        }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    // Persist only session digests and CSRF state. Operator rotation invalidates
    // the entire browser store, just like the existing OAuth token epoch.
    func configure(file: URL, operatorCredential: String) {
        lock.lock();defer {lock.unlock()}
        let next = Self.digest(operatorCredential)
        if stateURL == file && epoch == next { return }
        stateURL=file;epoch=next;tickets.removeAll();entries.removeAll()
        if let data=try? Data(contentsOf:file),
           let store=try? JSONDecoder().decode(Store.self,from:data),store.epoch==epoch {
            let now=Date().timeIntervalSince1970
            entries=store.entries.filter { $0.value.principal.expiresAt > now }
        }
    }
    private func persistLocked() -> Bool {
        guard let stateURL else { return true } // isolated unit tests
        do {
            try FileManager.default.createDirectory(at:stateURL.deletingLastPathComponent(),withIntermediateDirectories:true)
            let data=try JSONEncoder().encode(Store(epoch:epoch,entries:entries))
            // Stage a private file before atomic replacement; no cleartext
            // cookie secrets are written, even during the atomic write.
            let tmp=stateURL.deletingLastPathComponent().appendingPathComponent(".browser-sessions-"+UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:tmp) }
            guard FileManager.default.createFile(atPath:tmp.path,contents:data,attributes:[.posixPermissions:0o600]) else{return false}
            if FileManager.default.fileExists(atPath:stateURL.path) {
                _=try FileManager.default.replaceItemAt(stateURL,withItemAt:tmp,options:.usingNewMetadataOnly)
            } else {try FileManager.default.moveItem(at:tmp,to:stateURL)}
            return true
        } catch {return false}
    }
    private func loginLocked(principal: Principal) -> (cookie: String, csrf: String)? {
        let now=Date().timeIntervalSince1970
        guard principal.expiresAt>now else{return nil}
        entries=entries.filter { $0.value.principal.expiresAt>now }
        let token=Self.secret(), csrf=Self.secret(),key=Self.digest(token)
        entries[key]=Session(csrf:csrf,principal:principal)
        guard persistLocked() else{entries.removeValue(forKey:key);return nil}
        let age=max(1,Int(principal.expiresAt-now))
        return ("neo_gateway_session=\(token); Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=\(age)",csrf)
    }
    func login(principal: Principal) -> (cookie: String, csrf: String)? {
        lock.lock();defer {lock.unlock()};return loginLocked(principal:principal)
    }
    // Keep the old in-memory unit-test entry point; production always supplies
    // a principal verified by NeoYOAuthService.
    func login() -> (cookie: String, csrf: String) {
        login(principal:Principal(clientID:nil,accessDigest:nil,
            expiresAt:Date().timeIntervalSince1970+8*3600))!
    }
    func ticket(principal:Principal)->String?{
        lock.lock();defer{lock.unlock()}
        let now=Date()
        guard principal.expiresAt>now.timeIntervalSince1970 else{return nil}
        tickets=tickets.filter{$0.value.expires>now}
        guard tickets.count<128 else{return nil}
        let token=Self.secret();tickets[Self.digest(token)]=Ticket(principal:principal,expires:now.addingTimeInterval(60))
        return token
    }
    func redeem(_ ticket:String,validate:(Principal)->Bool)->(cookie:String,csrf:String)?{
        lock.lock();defer{lock.unlock()}
        guard ticket.count<=128,let record=tickets.removeValue(forKey:Self.digest(ticket)),
            record.expires>Date(),validate(record.principal) else{return nil}
        return loginLocked(principal:record.principal)
    }
    private func cookieKey(_ header:String?)->String?{
        guard let token=header?.split(separator:";").map({$0.trimmingCharacters(in:.whitespaces)})
            .first(where:{$0.hasPrefix("neo_gateway_session=")})?.split(separator:"=",maxSplits:1).last,
            token.count<=128 else{return nil}
        return Self.digest(String(token))
    }
    func csrf(cookieHeader:String?,validate:(Principal)->Bool={_ in true})->String?{
        guard let key=cookieKey(cookieHeader) else{return nil}
        lock.lock();defer{lock.unlock()}
        guard let session=entries[key],session.principal.expiresAt>Date().timeIntervalSince1970,
            validate(session.principal) else{
            if entries.removeValue(forKey:key) != nil {_=persistLocked()}
            return nil
        }
        return session.csrf
    }
    func logout(cookieHeader:String?)->Bool{
        guard let key=cookieKey(cookieHeader) else{return true}
        lock.lock();defer{lock.unlock()}
        let old=entries.removeValue(forKey:key)
        guard persistLocked() else{entries[key]=old;return false}
        return true
    }
}

/// Prevent the loopback Models bearer token from following upstream 3xx redirects.
private final class UnifiedGatewayNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// macOS 11's URLSession streaming adapter. Unlike `data(for:)`, this does
/// not buffer a long-lived SSE response. Every callback suspends the upstream
/// task until its bytes have been acknowledged by NWConnection, preserving
/// ordered delivery and bounding transient memory to one network chunk.
private final class UnifiedGatewayLegacyStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let connection: NWConnection
    private let streaming: Bool
    private let lock = NSLock()
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private var completion: CheckedContinuation<Void, Error>?
    private var settled = false
    private var sentHeaders = false

    init(connection: NWConnection, streaming: Bool) {
        self.connection = connection
        self.streaming = streaming
    }

    var headersSent: Bool {
        lock.lock(); defer { lock.unlock() }
        return sentHeaders
    }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if settled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                completion = continuation
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                self.session = session
                let task = session.dataTask(with: request)
                dataTask = task
                lock.unlock()
                task.resume()
            }
        } onCancel: { [weak self] in
            self?.finish(.failure(CancellationError()))
        }
    }

    private func finish(_ value: Result<Void, Error>) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        let continuation = completion
        completion = nil
        let task = dataTask
        let session = session
        dataTask = nil
        self.session = nil
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(with: value)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward local Models bearer credentials to a redirect target.
        completionHandler(nil)
    }

    private func markHeadersSent() {
        lock.lock(); defer { lock.unlock() }
        sentHeaders = true
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        connection.send(content: UnifiedGatewayStream.header(
            status: http.statusCode,
            contentType: http.value(forHTTPHeaderField: "Content-Type"),
            streaming: streaming), completion: .contentProcessed { [weak self] error in
                if let error {
                    completionHandler(.cancel)
                    self?.finish(.failure(error))
                } else {
                    self?.markHeadersSent()
                    completionHandler(.allow)
                }
            })
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        // The URLSession delegate queue is private and serial. Waiting here
        // gives a bounded, ordered send: the next callback cannot overtake
        // this chunk or the terminal transfer-encoding marker.
        let acknowledged = DispatchSemaphore(value: 0)
        connection.send(content: UnifiedGatewayStream.packet(data),
                        completion: .contentProcessed { [weak self] error in
            if let error { self?.finish(.failure(error)) }
            acknowledged.signal()
        })
        if acknowledged.wait(timeout: .now() + 60) == .timedOut {
            finish(.failure(URLError(.timedOut)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        connection.send(content: Data("0\r\n\r\n".utf8),
                        completion: .contentProcessed { [weak self] error in
            if let error { self?.finish(.failure(error)) }
            else { self?.finish(.success(())) }
        })
    }
}

/// Sends each upstream chunk on completion before reading the next one; this
/// provides real backpressure rather than buffer-then-sendHTTP behavior.
enum UnifiedGatewayStream {
    fileprivate static func send(_ data: Data, _ connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {continuation.resume(throwing: error)}
                else {continuation.resume()}
            })
        }
    }
    fileprivate static func packet(_ data: Data) -> Data {
        var output=Data(String(data.count,radix:16).utf8)
        output.append(Data("\r\n".utf8));output.append(data);output.append(Data("\r\n".utf8))
        return output
    }
    fileprivate static func header(status: Int, contentType: String?, streaming: Bool, browserCookie: String? = nil) -> Data {
        var lines=["HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))",
                   "Transfer-Encoding: chunked", "Connection: close", "Cache-Control: no-store",
                   "X-Content-Type-Options: nosniff", "X-Frame-Options: DENY"]
        if let contentType {lines.append("Content-Type: \(contentType.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: ""))")}
        if streaming {lines.append("X-Accel-Buffering: no")}
        if let browserCookie, !browserCookie.contains("\r"), !browserCookie.contains("\n") { lines.append("Set-Cookie: "+browserCookie) }
        lines.append("");lines.append("")
        return Data(lines.joined(separator: "\r\n").utf8)
    }
    static func forward(connection: NWConnection, method: String, target: UnifiedGatewayRoute.Target,
                        query: String?, contentType: String?, idempotencyKey: String?,
                        body: Data?, browserCookie: String? = nil) async {
        var headersSent=false
        do {
            var components=URLComponents();components.scheme="http";components.host="127.0.0.1"
            components.port=target.port;components.path=target.path
            if let query,!query.isEmpty { components.percentEncodedQuery=query }
            guard let url=components.url else {throw URLError(.badURL)}
            var req=URLRequest(url:url);req.httpMethod=method
            req.setValue("identity", forHTTPHeaderField:"Accept-Encoding")
            // Only the allowlisted, authenticated browser report POST reaches
            // this branch. Synthesize intent; never relay client auth headers.
            if target.path == "/api/execution-report" && method == "POST" {
                req.setValue("1", forHTTPHeaderField:"X-Relay-Report")
            }
            if let contentType {req.setValue(contentType, forHTTPHeaderField:"Content-Type")}
            if target.path=="/orchestrator-chat/messages" && method=="POST",
               let idempotencyKey,
               idempotencyKey.range(of:"^[A-Za-z0-9_-]{8,128}$", options:.regularExpression) != nil {
                req.setValue(idempotencyKey,forHTTPHeaderField:"Idempotency-Key")
            }
            if let body {req.httpBody=body}
            if target.requiresModelToken {
                let tokenFile=NeoYPaths.serviceConfigDirectory.appendingPathComponent("models/token")
                let attrs=try FileManager.default.attributesOfItem(atPath:tokenFile.path)
                guard ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0 else {
                    throw URLError(.userAuthenticationRequired)
                }
                let token=try String(contentsOf:tokenFile,encoding:.utf8)
                    .trimmingCharacters(in:.whitespacesAndNewlines)
                guard token.count>=24 else {throw URLError(.userAuthenticationRequired)}
                req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization")
            }
            let config=URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest=target.streaming ? 3600 : 120
            config.timeoutIntervalForResource=target.streaming ? 3600 : 120
            config.httpShouldSetCookies=false
            config.urlCache=nil
            if #unavailable(macOS 12.0) {
                let legacy = UnifiedGatewayLegacyStream(connection: connection, streaming: target.streaming)
                do { try await legacy.run(req, configuration: config) }
                catch {
                    headersSent = legacy.headersSent
                    throw error
                }
                connection.cancel()
                return
            }
            let session=URLSession(configuration:config,delegate:UnifiedGatewayNoRedirect(),delegateQueue:nil)
            defer {session.invalidateAndCancel()}
            guard #available(macOS 12.0, *) else { throw URLError(.unsupportedURL) }
            let (bytes,response)=try await session.bytes(for:req)
            guard let http=response as? HTTPURLResponse else {throw URLError(.badServerResponse)}
            try await send(header(status:http.statusCode,contentType:http.value(forHTTPHeaderField:"Content-Type"),streaming:target.streaming, browserCookie: browserCookie),connection)
            headersSent=true
            var chunk=Data();chunk.reserveCapacity(8192)
            var tail:UInt8=0
            for try await byte in bytes {
                try Task.checkCancellation()
                chunk.append(byte)
                let ready=target.streaming && tail==10 && byte==10
                tail=byte
                if ready || chunk.count >= (target.streaming ? 1024 : 16_384) {
                    try await send(packet(chunk),connection)
                    chunk.removeAll(keepingCapacity:true)
                }
            }
            if !chunk.isEmpty {try await send(packet(chunk),connection)}
            try await send(Data("0\r\n\r\n".utf8),connection)
        } catch {
            if !headersSent && !Task.isCancelled {
                try? await send(header(status:502,contentType:"application/json",streaming:false),connection)
                try? await send(packet(Data(#"{"error":"upstream_unavailable"}"#.utf8)),connection)
                try? await send(Data("0\r\n\r\n".utf8),connection)
            }
            // Mid-stream termination is detected by a missing SSE terminal
            // event and recovered via the client's durable event cursor.
        }
        connection.cancel()
    }
}

final class UnifiedGatewayInFlight: @unchecked Sendable {
    static let shared=UnifiedGatewayInFlight()
    private let lock=NSLock()
    private var tasks: [ObjectIdentifier: Task<Void,Never>] = [:]
    func install(_ task: Task<Void,Never>, for connection: NWConnection) {
        lock.lock();defer {lock.unlock()}
        tasks[ObjectIdentifier(connection)]?.cancel()
        tasks[ObjectIdentifier(connection)]=task
    }
    func clear(for connection: NWConnection) {
        lock.lock();defer {lock.unlock()}
        tasks.removeValue(forKey:ObjectIdentifier(connection))
    }
    func cancel(for connection: NWConnection) {
        lock.lock()
        let task=tasks.removeValue(forKey:ObjectIdentifier(connection))
        lock.unlock()
        task?.cancel()
    }
}
