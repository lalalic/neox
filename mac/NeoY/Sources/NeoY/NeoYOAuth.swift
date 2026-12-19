import Foundation
import CryptoKit
import Security

struct NeoYOAuthHTTPResponse: Sendable {
    let status: Int
    let body: Data?
    let contentType: String
    let headers: [String: String]

    init(status: Int, body: Data? = nil, contentType: String = "application/json", headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.contentType = contentType
        self.headers = headers
    }
}

/// Minimal OAuth 2.1 authorization server for approved remote MCP clients.
///
/// The existing NeoY Core token remains the operator consent secret and a valid
/// Bearer credential for non-OAuth clients. OAuth access tokens are issued only
/// after /authorize receives the operator token or a narrowly scoped consent voucher.
final class NeoYOAuthService: @unchecked Sendable {
    private struct PendingAuth {
        let clientID: String
        let redirectURI: String
        let challenge: String
        let state: String?
        let resource: String?
        let issuer: String
        let expiresAt: Date
    }

    private struct SetupAuthorization {
        let redirectURI: String
        let expiresAt: Date
    }

    private struct MobilePairing {
        let id: String
        let rid: String
        let clientID: String
        let deviceID: String
        let verificationCode: String
        let externalClient: Bool
        let expiresAt: Date
        var approved = false
        var denied = false
        var voucher: String?
    }

    private struct PendingCode {
        let clientID: String
        let redirectURI: String
        let challenge: String
        let resource: String?
        let expiresAt: Date
        var ownerMobileDeviceID: UUID? = nil
    }

    private struct StoredToken: Codable {
        let digest: String
        let clientID: String
        let audience: String?
        let expiresAt: TimeInterval
        var renewUntil: TimeInterval? = nil
        var grantID: String? = nil
        var ownerMobileDeviceID: UUID? = nil
        var personalCodeDeviceID: UUID? = nil
    }

    private struct RegisteredClient: Codable {
        let id: String
        let redirectUris: [String]?
        let clientName: String
        let createdAt: TimeInterval
        var nodeBinding: String? = nil
        var lastRegistrationActivityAt: TimeInterval? = nil
    }

    private struct StoreFile: Codable {
        var version: Int = 1
        var clientID: String
        var tokenEpoch: String
        var access: [StoredToken]
        var refresh: [StoredToken]
        var migratedGatewayEpoch: String?
        var clients: [RegisteredClient]?
        var gatewayMigrationVersion: Int?
    }

    private struct GatewayToken: Decodable {
        let d: String
        let exp: TimeInterval
        let cid: String
        let aud: String?
    }

    private struct GatewayStore: Decodable {
        let bearerEpoch: String
        let access: [GatewayToken]
        let refresh: [GatewayToken]
        let clients: [RegisteredClient]?
    }

    private let lock = NSLock()
    private let clientID: String
    private let consentToken: String
    private let tokenEpoch: String
    private let stateURL: URL
    private let redirectStore: NeoYOAuthRedirectStore
    private var pendingAuth: [String: PendingAuth] = [:]
    private var setupAuthorizations: [String: SetupAuthorization] = [:]
    private var codes: [String: PendingCode] = [:]
    private var mobilePairings: [String: MobilePairing] = [:]
    private struct CodeApproval {
        let id: String, family: String, client: String, code: String
        let device: UUID
        let audience: String?
        let expiresAt: TimeInterval
        var denied = false
    }
    private var codeApproval: CodeApproval?
    private var mobilePairingThrottle: [String: Date] = [:]
    private var access: [String: StoredToken] = [:]
    private var refresh: [String: StoredToken] = [:]
    private var clients: [String: RegisteredClient] = [:]
    private var migratedGatewayEpoch: String?
    private var gatewayMigrationVersion = 0

    private let scope = "mcp"
    private let accessTTL: TimeInterval = 3600
    private let interactiveSessionTTL: TimeInterval = 8 * 3600
    private let refreshTTL: TimeInterval = 30 * 24 * 3600
    private let registrationLimit = 32
    private let registrationIdleTTL: TimeInterval = 30 * 24 * 3600
    private let registrationTouchInterval: TimeInterval = 24 * 3600
    private let codeTTL: TimeInterval = 60
    private let authTTL: TimeInterval = 300
    private let setupAuthorizationTTL: TimeInterval = 120
    private let mobilePairingTTL: TimeInterval
    private let mobilePairingThrottleInterval: TimeInterval = 5
    private let mobileClientPrefix = "Neo Mobile registered device: "
    private let externalClientPrefix = "Neo MCP client: "
    private let mobileCallback = "http://127.0.0.1:8765/neo/oauth/callback"
    private let mobilePairingApproval: (@MainActor @Sendable (String, String, String, @escaping @Sendable (Bool) -> Void) -> Void)?

    private let externalPairingApproval: (@MainActor @Sendable (String, String, String, @escaping @Sendable (Bool) -> Void) -> Void)?

    init(clientID: String, consentToken: String, stateURL: URL, gatewayStateURL: URL? = nil,
         mobilePairingTTL: TimeInterval = 120,
         mobilePairingApproval: (@MainActor @Sendable (String, String, String, @escaping @Sendable (Bool) -> Void) -> Void)? = nil,
         externalPairingApproval: (@MainActor @Sendable (String, String, String, @escaping @Sendable (Bool) -> Void) -> Void)? = nil) {
        self.clientID = clientID
        self.consentToken = consentToken
        self.tokenEpoch = Self.sha256(Self.sha256(consentToken))
        self.stateURL = stateURL
        self.mobilePairingApproval = mobilePairingApproval
        self.externalPairingApproval = externalPairingApproval
        self.mobilePairingTTL = mobilePairingTTL
        self.redirectStore = NeoYOAuthRedirectStore(directory: stateURL.deletingLastPathComponent())
        loadStore()
        if let gatewayStateURL { importGatewayStoreIfNeeded(from: gatewayStateURL) }
        lock.withLock {
            if clients.count >= registrationLimit,
               reclaimStaleRegistrationsLocked(now: Date()) {
                saveStoreLocked()
            }
        }
    }

    private static let nodeClientPrefix="Neo registered node: "
    private func nodeBinding(for clientName:String)->String?{
        guard clientName.hasPrefix(Self.nodeClientPrefix) else{return nil}
        let name=String(clientName.dropFirst(Self.nodeClientPrefix.count))
        let registry=stateURL.deletingLastPathComponent().appendingPathComponent("trusted-nodes.json")
        guard let data=try? Data(contentsOf:registry),
            let nodes=try? JSONDecoder().decode([NeoYNodeConfiguration].self,from:data),
            let node=nodes.first(where:{$0.name==name && $0.isEnabled}) else{return nil}
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        guard let identity=try? encoder.encode(node) else{return nil}
        return Self.sha256(identity.base64EncodedString())
    }
    private func clientAllowedLocked(_ id:String)->Bool{
        guard let client=clients[id],client.clientName.hasPrefix(Self.nodeClientPrefix) else{return true}
        guard let binding=client.nodeBinding else{return false}
        return nodeBinding(for:client.clientName)==binding
    }

    func isAuthorizedBearer(_ token: String?) -> Bool {
        guard let token, !token.isEmpty else { return false }
        if Self.constantTimeEqual(token, consentToken) { return true }
        let digest = Self.sha256(token)
        let now = Date().timeIntervalSince1970
        return lock.withLock {
            sweepLocked(now: now)
            guard let record=access[digest],record.expiresAt>now else{return false}
            return clientAllowedLocked(record.clientID)
        }
    }

    struct BrowserPrincipal: Codable, Equatable, Sendable {
        let clientID: String?
        let accessDigest: String?
        let expiresAt: TimeInterval
        var grantID: String? = nil
    }

    func browserPrincipal(_ credential: String?, remember: Bool) -> BrowserPrincipal? {
        guard let credential, !credential.isEmpty else { return nil }
        let now = Date().timeIntervalSince1970
        let maxLifetime = remember ? refreshTTL : interactiveSessionTTL
        if Self.constantTimeEqual(credential, consentToken) {
            return BrowserPrincipal(clientID: nil, accessDigest: nil, expiresAt: now + maxLifetime)
        }
        let digest = Self.sha256(credential)
        return lock.withLock {
            sweepLocked(now: now)
            guard let record = access[digest], record.expiresAt > now,
                clientAllowedLocked(record.clientID) else { return nil }
            let renewableUntil = refresh.values.filter {
                record.grantID != nil && $0.grantID == record.grantID &&
                    $0.clientID == record.clientID && $0.audience == record.audience
            }.map(\.expiresAt).max() ?? 0
            if remember && renewableUntil > now {
                return BrowserPrincipal(clientID: record.clientID, accessDigest: nil,
                    expiresAt: min(now + maxLifetime, renewableUntil),grantID:record.grantID)
            }
            return BrowserPrincipal(clientID: record.clientID, accessDigest: digest,
                expiresAt: min(now + maxLifetime, record.expiresAt))
        }
    }

    func browserPrincipalIsActive(_ principal: BrowserPrincipal) -> Bool {
        let now = Date().timeIntervalSince1970
        guard principal.expiresAt > now else { return false }
        guard let clientID = principal.clientID else { return true }
        return lock.withLock {
            sweepLocked(now: now)
            guard clientAllowedLocked(clientID) else{return false}
            if let digest = principal.accessDigest {
                return access[digest]?.clientID == clientID
            }
            return principal.grantID != nil && refresh.values.contains {
                $0.clientID==clientID && $0.grantID==principal.grantID && $0.expiresAt>now
            }
        }
    }

    // APNs registration is still operator-approved, but an enrolled Mobile
    // grant need not retain the long-lived Master access code.
    func isRegisteredMobileBearer(_ token:String?,deviceID:String?) -> Bool {
        guard let token,!token.isEmpty else{return false}
        let digest=Self.sha256(token),now=Date().timeIntervalSince1970
        return lock.withLock{
            sweepLocked(now:now)
            guard let current=access[digest],current.expiresAt>now,
                let name=clients[current.clientID]?.clientName,
                name.hasPrefix("Neo Mobile registered device: "),
                let deviceID,let supplied=UUID(uuidString:deviceID),
                UUID(uuidString:String(name.dropFirst("Neo Mobile registered device: ".count)))==supplied else{return false}
            return current.grantID != nil && refresh.values.contains{$0.clientID==current.clientID &&
                $0.grantID==current.grantID && $0.audience==current.audience && $0.expiresAt>now}
        }
    }

    /// Only Mac-approved, registered Neo Mobile grants may read the canonical,
    /// repository-scoped and credential-redacted Job timeline. Arbitrary OAuth
    /// clients, the consent token, expired and revoked mobile grants must fail.
    func isEnrolledMobileBearer(_ token: String?) -> Bool {
        guard let token, !token.isEmpty else { return false }
        let digest = Self.sha256(token), now = Date().timeIntervalSince1970
        return lock.withLock {
            sweepLocked(now: now)
            guard let current = access[digest], current.expiresAt > now,
                  clientAllowedLocked(current.clientID),
                  let name = clients[current.clientID]?.clientName,
                  name.hasPrefix("Neo Mobile registered device: "),
                  UUID(uuidString: String(name.dropFirst("Neo Mobile registered device: ".count))) != nil,
                  let grantID = current.grantID else { return false }
            return refresh.values.contains {
                $0.clientID == current.clientID && $0.grantID == grantID &&
                $0.audience == current.audience && $0.expiresAt > now
            }
        }
    }

    // Unlike ordinary Mobile reads, issuing a Personal browser code requires
    // provenance from the Mac-approved pairing voucher, not a claimed client name.
    func permitsPersonalCode(_ bearer: String?, deviceID: UUID, signInOnly: Bool = false) -> Bool {
        guard let bearer, !bearer.isEmpty else { return false }
        let now = Date().timeIntervalSince1970
        return lock.withLock {
            sweepLocked(now: now)
            guard let current = access[Self.sha256(bearer)], current.expiresAt > now,
                  (current.ownerMobileDeviceID == deviceID || (signInOnly && current.personalCodeDeviceID == deviceID)),
                  clientAllowedLocked(current.clientID),
                  let family = current.grantID else { return false }
            return refresh.values.contains {
                $0.clientID == current.clientID && $0.grantID == family &&
                $0.audience == current.audience && ($0.ownerMobileDeviceID == deviceID ||
                    (signInOnly && $0.personalCodeDeviceID == deviceID)) && $0.expiresAt > now
            }
        }
    }

    // Reuse the native approval window, without minting or exchanging a
    // pairing voucher. Explicit consent applies only to this exact live family.
    func requestPersonalCodeApproval(_ bearer: String?, deviceID: UUID) -> NeoYOAuthHTTPResponse {
        let headers = ["Cache-Control": "no-store"]
        guard let bearer, !bearer.isEmpty, let approval = mobilePairingApproval else {
            return json(status: 403, ["error":"approval_unavailable"], headers: headers)
        }
        let now = Date().timeIntervalSince1970
        let result: (CodeApproval, Bool)? = lock.withLock {
            sweepLocked(now: now)
            guard let token = access[Self.sha256(bearer)], token.expiresAt > now,
                  let family = token.grantID, clientAllowedLocked(token.clientID),
                  let client = clients[token.clientID], client.clientName.hasPrefix(mobileClientPrefix),
                  UUID(uuidString: String(client.clientName.dropFirst(mobileClientPrefix.count))) == deviceID,
                  client.redirectUris == [mobileCallback],
                  refresh.values.contains(where: { $0.clientID == token.clientID && $0.grantID == family &&
                    $0.audience == token.audience && $0.expiresAt > now }) else { return nil }
            if let active = codeApproval, active.expiresAt > now {
                guard active.family == family, active.client == token.clientID,
                      active.device == deviceID, active.audience == token.audience else { return nil }
                return (active, false)
            }
            let challenge = CodeApproval(id: "personal-code-" + UUID().uuidString, family: family,
                client: token.clientID, code: String(format: "%06d", Int.random(in: 0...999999)),
                device: deviceID, audience: token.audience, expiresAt: now + 90)
            codeApproval = challenge
            return (challenge, true)
        }
        guard let (challenge, created) = result else {
            return json(status: 403, ["error":"approval_unavailable"], headers: headers)
        }
        if challenge.denied {
            return json(status: 200, ["status":"denied"], headers: headers)
        }
        if created {
            Task { @MainActor in
                approval(challenge.id, challenge.device.uuidString, challenge.code) { [weak self] allowed in
                    self?.finishPersonalCodeApproval(id: challenge.id, allowed: allowed)
                }
            }
        }
        return json(status: 202, ["status":"approval_required","verificationCode":challenge.code], headers: headers)
    }

    private func finishPersonalCodeApproval(id: String, allowed: Bool) {
        lock.withLock {
            let now = Date().timeIntervalSince1970
            guard var approval = codeApproval, approval.id == id, !approval.denied,
                  approval.expiresAt > now else { return }
            func matches(_ item: StoredToken) -> Bool {
                item.clientID == approval.client && item.grantID == approval.family &&
                    item.audience == approval.audience && item.expiresAt > now
            }
            guard allowed, clientAllowedLocked(approval.client), refresh.values.contains(where: matches) else {
                approval.denied = true
                codeApproval = approval
                return
            }
            let oldAccess = access, oldRefresh = refresh
            access = access.mapValues { item in
                var token = item
                if matches(token) { token.personalCodeDeviceID = approval.device }
                return token
            }
            refresh = refresh.mapValues { item in
                var token = item
                if matches(token) { token.personalCodeDeviceID = approval.device }
                return token
            }
            if saveStoreLocked() {
                codeApproval = nil
            } else {
                access = oldAccess
                refresh = oldRefresh
                approval.denied = true
                codeApproval = approval
            }
        }
    }

    func challengeHeaders(origin: String) -> [String: String] {
        [
            "WWW-Authenticate": "Bearer resource_metadata=\"\(origin)/.well-known/oauth-protected-resource/mcp\", scope=\"\(scope)\"",
            "Cache-Control": "no-store"
        ]
    }

    func handle(method: String, path: String, requestTarget: String,
                headers: [String: String], body: Data?) -> NeoYOAuthHTTPResponse? {
        guard let origin = publicOrigin(headers: headers) else { return nil }

        let discoveryPaths: Set<String> = [
            "/.well-known/oauth-protected-resource",
            "/.well-known/oauth-protected-resource/mcp",
            "/.well-known/oauth-authorization-server",
            "/.well-known/oauth-authorization-server/mcp",
            "/.well-known/openid-configuration",
            "/.well-known/openid-configuration/mcp",
            "/mcp/.well-known/openid-configuration"
        ]

        if discoveryPaths.contains(path) {
            if method == "OPTIONS" {
                return NeoYOAuthHTTPResponse(status: 204, headers: discoveryHeaders())
            }
            guard method == "GET" || method == "HEAD" else {
                return json(status: 405, ["error": "method_not_allowed"],
                            headers: discoveryHeaders().merging(["Allow": "GET, HEAD, OPTIONS"]) { _, allowed in allowed })
            }
            let object: [String: Any]
            if path.contains("oauth-protected-resource") {
                let resource = path.hasSuffix("/mcp") ? origin + "/mcp" : origin
                object = [
                    "resource": resource,
                    "authorization_servers": [origin],
                    "bearer_methods_supported": ["header"],
                    "scopes_supported": [scope]
                ]
            } else {
                object = authorizationServerDocument(origin: origin)
            }
            let response = json(status: 200, object, headers: discoveryHeaders())
            return method == "HEAD" ? NeoYOAuthHTTPResponse(status: 200, headers: discoveryHeaders()) : response
        }

        switch (method, path) {
        case ("POST", "/mobile/pair/request"):
            return mobilePairRequest(body: body, headers: headers, origin: origin)
        case ("GET", "/mobile/pair/status"):
            return mobilePairStatus(requestTarget: requestTarget, headers: headers)
        case ("POST", "/mcp/pair/request"):
            return mobilePairRequest(body: body, headers: headers, origin: origin, externalClient: true)
        case ("GET", "/mcp/pair/status"):
            return mobilePairStatus(requestTarget: requestTarget, headers: headers, externalClient: true)
        case ("GET", "/authorize"):
            return authorizeGET(requestTarget: requestTarget, origin: origin)
        case ("POST", "/authorize"):
            let response = authorizePOST(body: body, origin: origin)
            NSLog("Neo OAuth approval: status=%d", response.status)
            return response
        case ("POST", "/token"):
            let response = tokenPOST(body: body, headers: headers)
            NSLog("Neo OAuth token exchange: status=%d", response.status)
            return response
        case ("POST", "/token/renew"):
            return renewAccessToken(headers: headers)
        case ("POST", "/revoke"):
            return revokePOST(body: body)
        case ("POST", "/register"):
            let response = registerPOST(body: body)
            // Only finite protocol metadata is logged; never request bodies,
            // callback identifiers, authorization codes or credentials.
            let object = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let requestedMethod = object?["token_endpoint_auth_method"]
            let authMethod: String
            switch requestedMethod as? String {
            case "none": authMethod = "none"
            case "client_secret_basic": authMethod = "client_secret_basic"
            case "client_secret_post": authMethod = "client_secret_post"
            case nil: authMethod = requestedMethod == nil ? "omitted" : "invalid"
            default: authMethod = "unsupported"
            }
            let redirects = object?["redirect_uris"] as? [String] ?? []
            let hasGeminiRedirect = redirects.contains { $0.hasPrefix("https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-") }
            let result = response.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let knownErrors: Set<String> = ["invalid_redirect_uri", "invalid_client_metadata", "temporarily_unavailable"]
            let error = result?["error"] as? String
            let outcome = error.map { knownErrors.contains($0) ? $0 : "other" } ?? "none"
            NSLog("Neo OAuth registration: status=%d method=%@ gemini=%@ error=%@ redirects=%d",
                  response.status, authMethod, hasGeminiRedirect ? "yes" : "no", outcome, redirects.count)
            if outcome == "invalid_redirect_uri" {
                for redirect in redirects.prefix(8) where !allowedRedirect(redirect) {
                    NSLog("Neo OAuth rejected redirect: %@", Self.redirectDiagnosticShape(redirect))
                }
            }
            return response
        default:
            return nil
        }
    }

    private func authorizationServerDocument(origin: String) -> [String: Any] {
        [
            "issuer": origin,
            "authorization_endpoint": origin + "/authorize",
            "token_endpoint": origin + "/token",
            "registration_endpoint": origin + "/register",
            "revocation_endpoint": origin + "/revoke",
            "revocation_endpoint_auth_methods_supported": ["none"],
            "response_types_supported": ["code"],
            "response_modes_supported": ["query"],
            "grant_types_supported": ["authorization_code", "refresh_token"],
            "token_endpoint_auth_methods_supported": ["none"],
            "code_challenge_methods_supported": ["S256"],
            "scopes_supported": [scope],
            "authorization_response_iss_parameter_supported": true
        ]
    }

    private func authorizeGET(requestTarget: String, origin: String) -> NeoYOAuthHTTPResponse {
        guard let components = URLComponents(string: "http://localhost\(requestTarget)") else {
            return html(status: 400, title: "Authorization failed", body: "Invalid authorization request.")
        }
        let q = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })
        guard let requestedClientID = q["client_id"], let client = knownClient(requestedClientID) else {
            return html(status: 400, title: "Authorization failed", body: "Unrecognised client_id.")
        }
        guard let redirect = q["redirect_uri"], redirectAllowed(redirect, for: client) else {
            return html(status: 400, title: "Authorization failed", body: "Unrecognised redirect_uri.")
        }
        guard q["response_type"] == "code" else {
            return oauthRedirect(redirect, params: errorParams("unsupported_response_type", state: q["state"], issuer: origin))
        }
        guard q["code_challenge_method"] == "S256",
              let challenge = q["code_challenge"], Self.validPKCE(challenge) else {
            return oauthRedirect(redirect, params: errorParams("invalid_request", state: q["state"], issuer: origin))
        }
        if let resource = q["resource"], resource != origin && resource != origin + "/mcp" {
            return oauthRedirect(redirect, params: errorParams("invalid_target", state: q["state"], issuer: origin))
        }

        let rid = Self.randomToken(bytes: 16)
        let accepted = lock.withLock {
            // Registration cleanup can race the earlier lookup. Recheck while
            // recording the pending request, and keep its client alive through approval.
            if requestedClientID != clientID {
                guard let current = clients[requestedClientID], current.id == client.id else { return false }
                if touchRegistrationLocked(current, now: Date().timeIntervalSince1970) != nil {
                    saveStoreLocked()
                }
            }
            sweepPendingLocked()
            pendingAuth[rid] = PendingAuth(clientID: requestedClientID, redirectURI: redirect, challenge: challenge,
                                           state: q["state"], resource: q["resource"], issuer: origin,
                                           expiresAt: Date().addingTimeInterval(authTTL))
            return true
        }
        guard accepted else {
            return html(status: 400, title: "Authorization failed", body: "Unrecognised client_id.")
        }
        let safeRID = Self.htmlEscape(rid)
        let safeIssuer = Self.htmlEscape(origin)
        let safeRedirect = Self.htmlEscape(redirect)
        // A trusted callback may redirect to another configured origin (Meta Muse
        // uses agent.meta.ai then muse.ai). Keep CSP in sync with operator config.
        let trustedOrigins = Set(([redirect] + ((try? redirectStore.list()) ?? [])).compactMap { value -> String? in
            guard let parts = URLComponents(string: value), let scheme = parts.scheme,
                  let host = parts.host else { return nil }
            let port = parts.port.map { ":\($0)" } ?? ""
            return "\(scheme)://\(host)\(port)"
        }).sorted().joined(separator: " ")
        let page = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>Authorize Neo</title><style>body{font:15px/1.5 -apple-system,system-ui,sans-serif;max-width:34rem;margin:3rem auto;padding:0 1.25rem}code{background:#f2f2f2;padding:.1rem .3rem;border-radius:3px;word-break:break-all}input{width:100%;padding:.5rem;box-sizing:border-box}button{margin-top:1rem;padding:.6rem 1.2rem}</style></head><body>
        <h1>Authorize Neo</h1><p>This grants the requesting MCP client the Neo capabilities enabled for remote access.</p>
        <p>Server: <code>\(safeIssuer)</code><br>Redirect: <code>\(safeRedirect)</code></p>
        <form method="post" action="/authorize"><input type="hidden" name="rid" value="\(safeRID)"><label for="token">Neo token</label><input id="token" type="password" name="token" autocomplete="off"><button type="submit">Approve</button></form>
        </body></html>
        """
        return NeoYOAuthHTTPResponse(status: 200, body: Data(page.utf8), contentType: "text/html; charset=utf-8", headers: [
            "Cache-Control": "no-store",
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'\(Self.isGeminiRelay(redirect) ? "" : " " + trustedOrigins); base-uri 'none'; frame-ancestors 'none'",
            "X-Frame-Options": "DENY",
            "Referrer-Policy": "no-referrer"
        ])
    }

    /// Issue a short-lived, one-use consent input for an explicitly selected
    /// third-party provider. The Core token is never copied to a browser node.
    /// Callers must enforce local authenticated operator access before use.
    func issueSetupAuthorization(provider: String, redirectURI: String? = nil) -> (secret: String, expiresAt: Date)? {
        let redirect: String
        switch provider {
        case "chatgpt": redirect = "https://chatgpt.com/connector_platform_oauth_redirect"
        case "claude": redirect = "https://claude.ai/api/mcp/auth_callback"
        case "grok": redirect = "https://grok.com/connectors-oauth-exchange-code/"
        case "gemini":
            // Gemini's redirect is per custom MCP connector. Only its
            // canonical Google OAuth relay family may receive a voucher.
            guard let requested = redirectURI, Self.isGeminiRelay(requested) else { return nil }
            redirect = requested
        default: return nil
        }
        if provider != "gemini" && redirectURI != nil { return nil }
        return lock.withLock {
            let now = Date()
            setupAuthorizations = setupAuthorizations.filter { $0.value.expiresAt > now }
            guard setupAuthorizations.count < 16 else { return nil }
            let secret = Self.randomToken(bytes: 32)
            let expiresAt = now.addingTimeInterval(setupAuthorizationTTL)
            setupAuthorizations[Self.sha256(secret)] =
                SetupAuthorization(redirectURI: redirect, expiresAt: expiresAt)
            return (secret: secret, expiresAt: expiresAt)
        }
    }

    private func redeemSetupAuthorization(_ value: String, pending: PendingAuth) -> Bool {
        guard value.count >= 32 else { return false }
        return lock.withLock {
            // Consume before checking provider so a failed attempt cannot
            // replay this authorization for another connector.
            guard let ticket = setupAuthorizations.removeValue(forKey: Self.sha256(value))
            else { return false }
            return ticket.expiresAt > Date()
                && ticket.redirectURI == pending.redirectURI
        }
    }

    private func authorizePOST(body: Data?, origin: String) -> NeoYOAuthHTTPResponse {
        let form = Self.form(body)
        guard let rid = form["rid"] else {
            return html(status: 400, title: "Authorization failed", body: "Missing request id.")
        }
        guard let pending = lock.withLock({ pendingAuth.removeValue(forKey: rid) }), pending.expiresAt > Date() else {
            return html(status: 400, title: "Authorization failed", body: "This approval link expired. Start again from ChatGPT.")
        }
        let presented = form["token"] ?? ""
        let isOperator = Self.constantTimeEqual(presented, consentToken)
        let pairing = isOperator ? nil : redeemMobilePairing(presented, rid: rid, pending: pending)
        guard isOperator || pairing != nil
            || redeemSetupAuthorization(presented, pending: pending) else {
            return html(status: 403, title: "Authorization failed", body: "The Neo token did not match. Start the authorization flow again.")
        }
        guard let client = knownClient(pending.clientID), redirectAllowed(pending.redirectURI, for: client) else {
            return html(status: 403, title: "Authorization failed", body: "This callback is no longer configured. Start the authorization flow again.")
        }
        let code = Self.randomToken(bytes: 32)
        let codeDigest = Self.sha256(code)
        lock.withLock {
            codes[codeDigest] = PendingCode(clientID: pending.clientID, redirectURI: pending.redirectURI,
                                            challenge: pending.challenge, resource: pending.resource,
                                            expiresAt: Date().addingTimeInterval(codeTTL),
                                            ownerMobileDeviceID: pairing.flatMap { $0.externalClient ? nil : UUID(uuidString: $0.deviceID) })
        }
        var params = ["code": code, "iss": pending.issuer]
        if let state = pending.state { params["state"] = state }
        if Self.isGeminiRelay(pending.redirectURI) {
            // Google relays may navigate to another Google origin. Complete
            // the consent POST locally, then initiate a separate GET navigation
            // without submitting form data or expanding the consent page CSP.
            let response = oauthRedirect(pending.redirectURI, params: params)
            guard let location = response.headers["Location"] else {
                return html(status: 500, title: "Authorization failed", body: "Unable to construct callback.")
            }
            let escaped = Self.htmlEscape(location)
            let page = """
            <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="refresh" content="0;url=\(escaped)"><title>Continue to Google</title></head><body><h1>Authorization approved</h1><p><a href="\(escaped)" rel="noreferrer">Continue to Google</a></p></body></html>
            """
            return NeoYOAuthHTTPResponse(status: 200, body: Data(page.utf8), contentType: "text/html; charset=utf-8", headers: [
                "Cache-Control": "no-store",
                "Content-Security-Policy": "default-src 'none'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
                "X-Frame-Options": "DENY",
                "Referrer-Policy": "no-referrer"
            ])
        }
        return oauthRedirect(pending.redirectURI, params: params)
    }

    private func mobilePairRequest(body: Data?, headers: [String: String], origin: String,
                                   externalClient: Bool = false) -> NeoYOAuthHTTPResponse {
        guard headers["origin"] == nil, mobilePairingTransportAllowed(headers: headers) else {
            return json(status: 403, ["error": "forbidden"], headers: ["Cache-Control": "no-store"])
        }
        guard let body, body.count <= 1024,
              headers["content-type"]?.lowercased().hasPrefix("application/json") == true,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object.count == 3,
              let rid = object["rid"] as? String, !rid.isEmpty, rid.count <= 128,
              let deviceID = object["device_id"] as? String,
              let deviceUUID = UUID(uuidString: deviceID),
              let verificationCode = object["verification_code"] as? String,
              verificationCode.range(of: #"^[0-9]{6}$"#, options: .regularExpression) != nil else {
            return json(status: 400, ["error": "invalid_request"], headers: ["Cache-Control": "no-store"])
        }
        let prefix = externalClient ? externalClientPrefix : mobileClientPrefix
        let clientName = prefix + deviceID
        let now = Date()
        guard let pairingID = Self.secureRandomToken(bytes: 32) else {
            return json(status: 503, ["error": "temporarily_unavailable"], headers: ["Cache-Control": "no-store"])
        }
        let pairing: MobilePairing? = lock.withLock {
            sweepPendingLocked()
            mobilePairings = mobilePairings.filter { $0.value.expiresAt > now }
            mobilePairingThrottle = mobilePairingThrottle.filter { now.timeIntervalSince($0.value) < 60 }
            guard let pending = pendingAuth[rid], pending.expiresAt > now,
                  pending.issuer == origin,
                  pending.redirectURI == mobileCallback,
                  Self.validPKCE(pending.challenge),
                  let client = clients[pending.clientID],
                  client.clientName == clientName,
                  client.redirectUris?.contains(mobileCallback) == true,
                  let registeredUUID = UUID(uuidString: String(client.clientName.dropFirst(prefix.count))),
                  registeredUUID == deviceUUID,
                  mobilePairings.values.filter({ $0.expiresAt > now && !$0.denied && !$0.approved }).count < 3,
                  mobilePairingThrottle[deviceID].map({ now.timeIntervalSince($0) >= mobilePairingThrottleInterval }) ?? true else {
                return nil
            }
            mobilePairingThrottle[deviceID] = now
            let created = MobilePairing(id: pairingID, rid: rid, clientID: pending.clientID,
                deviceID: deviceID, verificationCode: verificationCode, externalClient: externalClient,
                expiresAt: now.addingTimeInterval(mobilePairingTTL))
            mobilePairings[pairingID] = created
            return created
        }
        guard let pairing else {
            return json(status: 429, ["error": "invalid_or_throttled_request"], headers: ["Cache-Control": "no-store"])
        }
        guard let approval = externalClient ? externalPairingApproval : mobilePairingApproval else {
            resolveMobilePairing(id: pairing.id, allowed: false)
            return json(status: 503, ["error": "operator_prompt_unavailable"], headers: ["Cache-Control": "no-store"])
        }
        Task { @MainActor in
            approval(pairing.id, pairing.deviceID, pairing.verificationCode) { [weak self] allowed in
                self?.resolveMobilePairing(id: pairing.id, allowed: allowed)
            }
        }
        return json(status: 202, ["id": pairing.id, "status": "pending"], headers: ["Cache-Control": "no-store"])
    }

    private func mobilePairStatus(requestTarget: String, headers: [String: String],
                                  externalClient: Bool = false) -> NeoYOAuthHTTPResponse {
        guard headers["origin"] == nil, mobilePairingTransportAllowed(headers: headers) else {
            return json(status: 403, ["error": "forbidden"], headers: ["Cache-Control": "no-store"])
        }
        guard let components = URLComponents(string: "http://localhost\(requestTarget)"),
              let items = components.queryItems, items.count == 1,
              items[0].name == "id", let id = items[0].value,
              id.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil else {
            return json(status: 404, ["error": "not_found"], headers: ["Cache-Control": "no-store"])
        }
        let state: [String: Any]? = lock.withLock {
            guard var pairing = mobilePairings[id], pairing.externalClient == externalClient else { return nil }
            if pairing.expiresAt <= Date() {
                pairing.denied = true
                pairing.approved = false
                pairing.voucher = nil
                mobilePairings[id] = pairing
            }
            let status = pairing.approved ? "approved" : (pairing.denied ? "denied" : "pending")
            var value: [String: Any] = ["status": status]
            if status == "approved", let voucher = pairing.voucher { value["voucher"] = voucher }
            return value
        }
        guard let state else { return json(status: 404, ["error": "not_found"], headers: ["Cache-Control": "no-store"]) }
        return json(status: 200, state, headers: ["Cache-Control": "no-store"])
    }

    private func resolveMobilePairing(id: String, allowed: Bool) {
        lock.withLock {
            guard var pairing = mobilePairings[id], pairing.expiresAt > Date(), !pairing.approved, !pairing.denied,
                  pendingAuth[pairing.rid]?.clientID == pairing.clientID else { return }
            if allowed {
                guard let voucher = Self.secureRandomToken(bytes: 32) else {
                    pairing.denied = true
                    mobilePairings[id] = pairing
                    return
                }
                pairing.approved = true
                pairing.voucher = voucher
            } else {
                pairing.denied = true
            }
            mobilePairings[id] = pairing
        }
    }

    private func redeemMobilePairing(_ value: String, rid: String, pending: PendingAuth) -> MobilePairing? {
        let digest = Self.sha256(value)
        return lock.withLock {
            guard let entry = mobilePairings.first(where: { $0.value.voucher.map(Self.sha256) == digest }),
                  var pairing = mobilePairings[entry.key], pairing.approved, !pairing.denied,
                  pairing.expiresAt > Date(), pairing.rid == rid, pairing.clientID == pending.clientID,
                  pending.redirectURI == mobileCallback else { return nil }
            pairing.voucher = nil
            mobilePairings[entry.key] = pairing
            return pairing
        }
    }

    private func mobilePairingTransportAllowed(headers: [String: String]) -> Bool {
        let host = headers["host"]?.lowercased() ?? ""
        let isLoopbackHost = host == "localhost" || host.hasPrefix("localhost:")
            || host == "127.0.0.1" || host.hasPrefix("127.0.0.1:")
            || host == "[::1]" || host.hasPrefix("[::1]:")
        if headers["x-neo-direct-loopback"] == "true" && isLoopbackHost {
            return true
        }
        return headers["x-forwarded-proto"]?.lowercased() == "https"
            && headers["x-neo-connection-loopback"] == "true"
            && (headers["cf-ray"] != nil || headers["cf-connecting-ip"] != nil)
    }

    private func tokenPOST(body: Data?, headers: [String: String]) -> NeoYOAuthHTTPResponse {
        var form = Self.form(body)
        if form["client_id"] == nil, let auth = headers["authorization"], auth.lowercased().hasPrefix("basic ") {
            let raw = String(auth.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if let data = Data(base64Encoded: raw), let decoded = String(data: data, encoding: .utf8),
               let colon = decoded.firstIndex(of: ":") {
                form["client_id"] = String(decoded[..<colon]).removingPercentEncoding ?? String(decoded[..<colon])
            }
        }
        guard let requestedClientID = form["client_id"], knownClient(requestedClientID) != nil else {
            return oauthError(status: 401, code: "invalid_client", description: "unknown client_id")
        }

        switch form["grant_type"] {
        case "authorization_code":
            guard let code = form["code"], !code.isEmpty else { return oauthError(status: 400, code: "invalid_request", description: "code is required") }
            let digest = Self.sha256(code)
            guard let record = lock.withLock({ codes.removeValue(forKey: digest) }), record.expiresAt > Date() else {
                return oauthError(status: 400, code: "invalid_grant", description: "unknown or expired authorization code")
            }
            guard record.clientID == requestedClientID else {
                return oauthError(status: 400, code: "invalid_grant", description: "client_id mismatch")
            }
            guard let client = knownClient(record.clientID), redirectAllowed(record.redirectURI, for: client) else {
                return oauthError(status: 400, code: "invalid_grant", description: "callback is no longer configured")
            }
            if let redirect = form["redirect_uri"], redirect != record.redirectURI {
                return oauthError(status: 400, code: "invalid_grant", description: "redirect_uri mismatch")
            }
            guard let verifier = form["code_verifier"], Self.validPKCE(verifier) else {
                return oauthError(status: 400, code: "invalid_request", description: "valid code_verifier required")
            }
            guard Self.pkceChallenge(verifier) == record.challenge else {
                return oauthError(status: 400, code: "invalid_grant", description: "PKCE verification failed")
            }
            return issueTokens(clientID: record.clientID, audience: record.resource, ownerMobileDeviceID: record.ownerMobileDeviceID)

        case "refresh_token":
            guard let token = form["refresh_token"], !token.isEmpty else { return oauthError(status: 400, code: "invalid_request", description: "refresh_token is required") }
            let digest = Self.sha256(token)
            let now = Date().timeIntervalSince1970
            // Consume and rotate under the same lock. A concurrent cookie
            // validation must never see a transient missing refresh grant.
            return lock.withLock {
                sweepLocked(now: now)
                guard let record = refresh[digest], record.clientID == requestedClientID,
                    record.expiresAt > now,clientAllowedLocked(record.clientID) else {
                    return oauthError(status:400,code:"invalid_grant",description:"unknown or expired refresh token")
                }
                refresh.removeValue(forKey:digest)
                return issueTokensLocked(clientID:record.clientID,audience:record.audience,grantID:record.grantID,ownerMobileDeviceID:record.ownerMobileDeviceID, personalCodeDeviceID:record.personalCodeDeviceID)
            }

        default:
            return oauthError(status: 400, code: "unsupported_grant_type", description: "unsupported grant_type")
        }
    }

    // An interactive, operator-approved access token can renew itself only until
    // the original eight-hour session deadline. A renewed token replaces the old
    // one. The Core/operator token and ordinary OAuth tokens cannot use this route.
    private func renewAccessToken(headers: [String: String]) -> NeoYOAuthHTTPResponse {
        guard let header = headers["authorization"], header.lowercased().hasPrefix("bearer ") else {
            return oauthError(status: 401, code: "invalid_token", description: "Bearer access token required")
        }
        let presented = String(header.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        guard !presented.isEmpty else {
            return oauthError(status: 401, code: "invalid_token", description: "Bearer access token required")
        }
        let digest = Self.sha256(presented)
        let now = Date().timeIntervalSince1970
        let nextToken = Self.randomToken(bytes: 32)
        let result = lock.withLock { () -> (expiresIn: Int, sessionRemaining: Int)? in
            sweepLocked(now: now)
            guard let existing = access[digest], let deadline = existing.renewUntil,
                  existing.expiresAt > now,
                  deadline > now + 1,
                  clients[existing.clientID]?.clientName == "Z.ai interactive" else { return nil }
            let nextExpiry = min(now + accessTTL, deadline)
            access.removeValue(forKey: digest)
            access[Self.sha256(nextToken)] = StoredToken(
                digest: Self.sha256(nextToken), clientID: existing.clientID,
                audience: existing.audience, expiresAt: nextExpiry, renewUntil: deadline
            )
            saveStoreLocked()
            return (max(1, Int(nextExpiry - now)), max(0, Int(deadline - now)))
        }
        guard let result else {
            return oauthError(status: 401, code: "invalid_token", description: "Access token cannot be renewed")
        }
        return json(status: 200, [
            "access_token": nextToken, "token_type": "Bearer", "scope": scope,
            "expires_in": result.expiresIn, "session_expires_in": result.sessionRemaining
        ], headers: ["Cache-Control": "no-store"])
    }

    private func revokePOST(body: Data?) -> NeoYOAuthHTTPResponse {
        let form = Self.form(body)
        if let token = form["token"] {
            let digest = Self.sha256(token)
            lock.withLock {
                if form["revoke_grant"]=="true",let record=refresh[digest],let grantID=record.grantID {
                    access=access.filter{$0.value.grantID != grantID}
                    refresh=refresh.filter{$0.value.grantID != grantID}
                    if let client=clients[record.clientID],
                        (client.clientName.hasPrefix("Neo registered node: ") ||
                         client.clientName.hasPrefix("Neo Mobile registered device: ") ||
                         client.clientName.hasPrefix("Neo registered device: ") ||
                         client.clientName.hasPrefix(externalClientPrefix)),
                        !access.values.contains(where:{$0.clientID==record.clientID}),
                        !refresh.values.contains(where:{$0.clientID==record.clientID}) {
                        clients.removeValue(forKey:record.clientID)
                    }
                }else{
                    access.removeValue(forKey:digest)
                    refresh.removeValue(forKey:digest)
                }
                saveStoreLocked()
            }
        }
        return NeoYOAuthHTTPResponse(status: 200, headers: ["Cache-Control": "no-store"])
    }

    private func registerPOST(body: Data?) -> NeoYOAuthHTTPResponse {
        guard let body,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return oauthError(status: 400, code: "invalid_client_metadata", description: "registration body must be JSON")
        }
        guard let redirectUris = object["redirect_uris"] as? [String], !redirectUris.isEmpty,
              redirectUris.allSatisfy(allowedRedirect) else {
            return oauthError(status: 400, code: "invalid_redirect_uri",
                              description: "all redirect_uris must be approved OAuth callback URLs")
        }
        if let method = object["token_endpoint_auth_method"] as? String, method != "none" {
            return oauthError(status: 400, code: "invalid_client_metadata",
                              description: "only token_endpoint_auth_method=none is supported")
        }
        if let grants = object["grant_types"] as? [String],
           grants.contains(where: { !["authorization_code", "refresh_token"].contains($0) }) {
            return oauthError(status: 400, code: "invalid_client_metadata", description: "unsupported grant_types")
        }
        if let responses = object["response_types"] as? [String], responses.contains(where: { $0 != "code" }) {
            return oauthError(status: 400, code: "invalid_client_metadata", description: "unsupported response_types")
        }

        let redirects = Array(Set(redirectUris)).sorted()
        let name = String((object["client_name"] as? String ?? "ChatGPT").prefix(200))
        let binding=nodeBinding(for:name)
        if name.hasPrefix(Self.nodeClientPrefix),binding==nil{
            return oauthError(status:400,code:"invalid_client_metadata",description:"registered Neo node is not enabled")
        }
        let fingerprint = redirects.joined(separator: "\u{0}") + "\u{1}" + name + (binding.map{"\u{1}"+$0} ?? "")
        let id = "neo-dcr-" + Self.sha256(fingerprint).prefix(32)
        let record = lock.withLock { () -> RegisteredClient? in
            let now = Date()
            if let existing = clients[id] {
                if let updated = touchRegistrationLocked(existing, now: now.timeIntervalSince1970) {
                    saveStoreLocked()
                    return updated
                }
                return existing
            }
            let reclaimed = clients.count >= registrationLimit && reclaimStaleRegistrationsLocked(now: now)
            guard clients.count < registrationLimit else {
                if reclaimed { saveStoreLocked() }
                return nil
            }
            let created = RegisteredClient(id: id, redirectUris: redirects, clientName: name,
                                           createdAt: now.timeIntervalSince1970, nodeBinding: binding)
            clients[id] = created
            saveStoreLocked()
            return created
        }
        guard let record else {
            return oauthError(status: 429, code: "temporarily_unavailable",
                              description: "dynamic client registration capacity reached")
        }
        return json(status: 201, [
            "client_id": record.id,
            "client_id_issued_at": Int(record.createdAt),
            "client_name": record.clientName,
            "redirect_uris": record.redirectUris ?? [],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        ], headers: ["Cache-Control": "no-store"])
    }

    // Avoid a disk write for each retry while preserving a useful restart/approval grace period.
    private func touchRegistrationLocked(_ client: RegisteredClient, now: TimeInterval) -> RegisteredClient? {
        guard now - (client.lastRegistrationActivityAt ?? client.createdAt) >= registrationTouchInterval else {
            return nil
        }
        var updated = client
        updated.lastRegistrationActivityAt = now
        clients[updated.id] = updated
        return updated
    }

    private func reclaimStaleRegistrationsLocked(now: Date) -> Bool {
        let epoch = now.timeIntervalSince1970
        var protected = Set(access.values.filter { $0.expiresAt > epoch }.map(\.clientID))
        protected.formUnion(refresh.values.filter { $0.expiresAt > epoch }.map(\.clientID))
        protected.formUnion(pendingAuth.values.filter { $0.expiresAt > now }.map(\.clientID))
        protected.formUnion(codes.values.filter { $0.expiresAt > now }.map(\.clientID))
        protected.formUnion(mobilePairings.values.filter { $0.expiresAt > now && !$0.denied }.map(\.clientID))
        let count = clients.count
        clients = clients.filter { _, client in
            client.nodeBinding != nil || protected.contains(client.id)
                || epoch - (client.lastRegistrationActivityAt ?? client.createdAt) < registrationIdleTTL
        }
        return clients.count != count
    }

    private func knownClient(_ id: String) -> RegisteredClient? {
        guard !id.isEmpty else { return nil }
        if id == clientID {
            return RegisteredClient(id: id, redirectUris: nil, clientName: "Configured OAuth client", createdAt: 0)
        }
        return lock.withLock { clientAllowedLocked(id) ? clients[id] : nil }
    }

    private func redirectAllowed(_ value: String, for client: RegisteredClient) -> Bool {
        guard allowedRedirect(value) else { return false }
        return client.redirectUris?.contains(value) ?? true
    }

    private func issueTokens(clientID: String, audience: String?, ownerMobileDeviceID: UUID? = nil) -> NeoYOAuthHTTPResponse {
        lock.withLock {
            guard clientAllowedLocked(clientID) else{return oauthError(status:400,code:"invalid_grant",description:"registered node no longer trusted")}
            return issueTokensLocked(clientID:clientID,audience:audience,ownerMobileDeviceID:ownerMobileDeviceID)
        }
    }

    private func issueTokensLocked(clientID: String, audience: String?, grantID:String?=nil, ownerMobileDeviceID: UUID? = nil, personalCodeDeviceID: UUID? = nil) -> NeoYOAuthHTTPResponse {
        let family=grantID ?? UUID().uuidString
        let now = Date().timeIntervalSince1970
        let accessToken = Self.randomToken(bytes: 32)
        let refreshToken = Self.randomToken(bytes: 32)
        let interactive = clients[clientID]?.clientName == "Z.ai interactive"
        let renewUntil = interactive ? now + interactiveSessionTTL : nil
        let accessRecord = StoredToken(digest: Self.sha256(accessToken), clientID: clientID,
                                       audience: audience, expiresAt: now + accessTTL, renewUntil: renewUntil,grantID:family,ownerMobileDeviceID:ownerMobileDeviceID, personalCodeDeviceID:personalCodeDeviceID)
        let refreshRecord = StoredToken(digest: Self.sha256(refreshToken), clientID: clientID, audience: audience, expiresAt: now + refreshTTL,grantID:family,ownerMobileDeviceID:ownerMobileDeviceID, personalCodeDeviceID:personalCodeDeviceID)
        sweepLocked(now: now)
        access[accessRecord.digest] = accessRecord
        if !interactive { refresh[refreshRecord.digest] = refreshRecord }
        saveStoreLocked()
        var response: [String: Any] = [
            "access_token": accessToken,
            "token_type": "Bearer",
            "expires_in": Int(accessTTL),
            "scope": scope
        ]
        if let renewUntil {
            response["session_expires_in"] = Int(renewUntil - now)
        } else {
            response["refresh_token"] = refreshToken
        }
        return json(status: 200, response, headers: ["Cache-Control": "no-store"])
    }

    private func oauthRedirect(_ redirect: String, params: [String: String]) -> NeoYOAuthHTTPResponse {
        var components = URLComponents(string: redirect)!
        let newItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        components.queryItems = (components.queryItems ?? []) + newItems
        return NeoYOAuthHTTPResponse(status: 302, headers: ["Location": components.url!.absoluteString, "Cache-Control": "no-store"])
    }

    private func errorParams(_ code: String, state: String?, issuer: String) -> [String: String] {
        var result = ["error": code, "iss": issuer]
        if let state { result["state"] = state }
        return result
    }

    private func oauthError(status: Int, code: String, description: String) -> NeoYOAuthHTTPResponse {
        json(status: status, ["error": code, "error_description": description], headers: ["Cache-Control": "no-store"])
    }

    private func html(status: Int, title: String, body: String) -> NeoYOAuthHTTPResponse {
        let html = "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(Self.htmlEscape(title))</title></head><body><h1>\(Self.htmlEscape(title))</h1><p>\(Self.htmlEscape(body))</p></body></html>"
        return NeoYOAuthHTTPResponse(status: status, body: Data(html.utf8), contentType: "text/html; charset=utf-8", headers: ["Cache-Control": "no-store"])
    }

    private func json(status: Int, _ object: [String: Any], headers: [String: String] = [:]) -> NeoYOAuthHTTPResponse {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return NeoYOAuthHTTPResponse(status: status, body: data, headers: headers)
    }

    private func discoveryHeaders() -> [String: String] {
        ["Cache-Control": "no-store", "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS"]
    }

    private func publicOrigin(headers: [String: String]) -> String? {
        guard let rawHost = headers["host"], rawHost.range(of: #"^[A-Za-z0-9.-]+(?::[0-9]{1,5})?$"#, options: .regularExpression) != nil else { return nil }
        // Cloudflare's Worker forwards to a separate tunnel-origin hostname.
        // The public OAuth issuer and resource must remain the canonical host.
        if (headers["cf-ray"] != nil || headers["cf-connecting-ip"] != nil),
           let canonical = NeoYDeploymentSettingsStore.load().publicOrigin {
            return canonical
        }
        let proto = headers["x-forwarded-proto"]?.lowercased() == "https" ? "https" : "http"
        return "\(proto)://\(rawHost)"
    }

    private func loadStore() {
        lock.withLock {
            guard let data = try? Data(contentsOf: stateURL), let stored = try? JSONDecoder().decode(StoreFile.self, from: data),
                  stored.clientID == clientID, stored.tokenEpoch == tokenEpoch else {
                access = [:]; refresh = [:]; saveStoreLocked(); return
            }
            // Retired-host tokens are bound to an issuer that is no longer
            // reachable. Remove only those records, never active canonical
            // neo.qili2.com grants or unrelated registered OAuth clients.
            let activeAccess = stored.access.filter { !NeoYRetiredPublicHostname.matchesAudience($0.audience) }
            let activeRefresh = stored.refresh.filter { !NeoYRetiredPublicHostname.matchesAudience($0.audience) }
            let prunedRetired = activeAccess.count != stored.access.count || activeRefresh.count != stored.refresh.count
            access = Dictionary(uniqueKeysWithValues: activeAccess.map { ($0.digest, $0) })
            refresh = Dictionary(uniqueKeysWithValues: activeRefresh.map { ($0.digest, $0) })
            clients = Dictionary(uniqueKeysWithValues: (stored.clients ?? []).map { ($0.id, $0) })
            migratedGatewayEpoch = stored.migratedGatewayEpoch
            gatewayMigrationVersion = stored.gatewayMigrationVersion ?? 0
            sweepLocked(now: Date().timeIntervalSince1970)
            if prunedRetired { saveStoreLocked() }
        }
    }

    @discardableResult
    private func saveStoreLocked() -> Bool {
        let file = StoreFile(clientID: clientID, tokenEpoch: tokenEpoch, access: Array(access.values),
                             refresh: Array(refresh.values), migratedGatewayEpoch: migratedGatewayEpoch,
                             clients: Array(clients.values), gatewayMigrationVersion: gatewayMigrationVersion)
        guard let data = try? JSONEncoder().encode(file) else { return false }
        let dir = stateURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do { try data.write(to: stateURL, options: .atomic) } catch { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
        return true
    }

    private func importGatewayStoreIfNeeded(from url: URL) {
        guard let data = try? Data(contentsOf: url),
              let gateway = try? JSONDecoder().decode(GatewayStore.self, from: data),
              gateway.bearerEpoch == Self.gatewayTokenEpoch(consentToken) else { return }
        let now = Date().timeIntervalSince1970
        lock.withLock {
            guard gatewayMigrationVersion < 2 else { return }
            for client in gateway.clients ?? [] where validRegisteredClient(client) {
                clients[client.id] = client
            }
            let knownClientIDs = Set(clients.keys).union([clientID])
            for token in gateway.access where knownClientIDs.contains(token.cid) && token.exp / 1000 > now && Self.validDigest(token.d)
                && !NeoYRetiredPublicHostname.matchesAudience(token.aud) {
                access[token.d] = StoredToken(digest: token.d, clientID: token.cid,
                                              audience: token.aud, expiresAt: token.exp / 1000)
            }
            for token in gateway.refresh where knownClientIDs.contains(token.cid) && token.exp / 1000 > now && Self.validDigest(token.d)
                && !NeoYRetiredPublicHostname.matchesAudience(token.aud) {
                refresh[token.d] = StoredToken(digest: token.d, clientID: token.cid,
                                               audience: token.aud, expiresAt: token.exp / 1000)
            }
            migratedGatewayEpoch = gateway.bearerEpoch
            gatewayMigrationVersion = 2
            saveStoreLocked()
        }
    }

    private static func gatewayTokenEpoch(_ token: String) -> String {
        let first = SHA256.hash(data: Data(token.utf8))
        return SHA256.hash(data: Data(first)).map { String(format: "%02x", $0) }.joined()
    }

    private static func validDigest(_ value: String) -> Bool {
        value.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
    }

    private func validRegisteredClient(_ client: RegisteredClient) -> Bool {
        client.id.range(of: #"^neo-dcr-[0-9a-f]{32}$"#, options: .regularExpression) != nil
            && !(client.redirectUris ?? []).isEmpty
            && (client.redirectUris ?? []).allSatisfy(allowedRedirect)
    }

    private func sweepLocked(now: TimeInterval) {
        access = access.filter { $0.value.expiresAt > now }
        refresh = refresh.filter { $0.value.expiresAt > now }
        if access.count > 256 { access = Dictionary(uniqueKeysWithValues: access.values.sorted { $0.expiresAt > $1.expiresAt }.prefix(256).map { ($0.digest, $0) }) }
        if refresh.count > 256 { refresh = Dictionary(uniqueKeysWithValues: refresh.values.sorted { $0.expiresAt > $1.expiresAt }.prefix(256).map { ($0.digest, $0) }) }
    }

    private func sweepPendingLocked() {
        let now = Date()
        pendingAuth = pendingAuth.filter { $0.value.expiresAt > now }
        codes = codes.filter { $0.value.expiresAt > now }
        if pendingAuth.count > 32 { pendingAuth.removeValue(forKey: pendingAuth.min { $0.value.expiresAt < $1.value.expiresAt }!.key) }
        if codes.count > 32 { codes.removeValue(forKey: codes.min { $0.value.expiresAt < $1.value.expiresAt }!.key) }
    }

    private static func form(_ body: Data?) -> [String: String] {
        guard let body, let string = String(data: body, encoding: .utf8) else { return [:] }
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            return object.reduce(into: [:]) { result, pair in
                if pair.value is NSNull { return }
                result[pair.key] = String(describing: pair.value)
            }
        }
        var result: [String: String] = [:]
        for pair in string.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(parts[0])
            let raw = parts.count > 1 ? String(parts[1]) : ""
            result[key] = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
        }
        return result
    }

    // Retain only structural metadata for a rejected URL. Never log an
    // identifier, untrusted hostname, query, fragment or credential.
    static func redirectDiagnosticShape(_ value: String) -> String {
        guard let uri = URLComponents(string: value) else { return "malformed" }
        let scheme = uri.scheme == "https" ? "https" : (uri.scheme == "http" ? "http" : "other")
        let host = uri.host == "oauth-redirect.googleusercontent.com" ? "google" : "other"
        let prefix = "/r/user_bound_custom-mcp-"
        let path = uri.percentEncodedPath
        let family = path.hasPrefix(prefix)
        let suffix = family ? String(path.dropFirst(prefix.count)) : ""
        let shape = String(suffix.utf8.prefix(128).map { byte -> Character in
            switch byte {
            case 48...57, 97...102: return "h"
            case 65...70: return "H"
            case 103...122, 71...90: return "x"
            case 45: return "-"
            case 95: return "_"
            case 47: return "/"
            case 46: return "."
            case 37: return "%"
            default: return "?"
            }
        })
        return "scheme=\(scheme) host=\(host) family=\(family) suffixBytes=\(suffix.utf8.count) shape=\(shape) port=\(uri.port != nil) userinfo=\(uri.user != nil || uri.password != nil) query=\(uri.query != nil) fragment=\(uri.fragment != nil)"
    }

    private func allowedRedirect(_ value: String) -> Bool {
        if (try? redirectStore.list().contains(value)) == true { return true }
        if let url = URLComponents(string: value), url.scheme == "http", url.host == "127.0.0.1",
           let port = url.port, (1024...65535).contains(port), url.path == "/neo/oauth/callback",
           url.user == nil, url.password == nil, url.query == nil, url.fragment == nil { return true }
        if value == "https://chatgpt.com/connector_platform_oauth_redirect" { return true }
        if value == "https://claude.ai/api/mcp/auth_callback" { return true }
        if value == "https://grok.com/connectors-oauth-exchange-code/" { return true }
        // Google documents six relay endpoints for a connected app (r/a
        // across production, sandbox and test). Restrict to the observed
        // custom-MCP identifier formats and match the raw canonical URI.
        // DCR still binds each client to its exact registered redirect URI.
        // https://developers.google.com/connected-apps/mcp/oauth
        if Self.isGeminiRelay(value) { return true }
        guard let url = URL(string: value), url.scheme == "https", url.host == "chatgpt.com", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil else { return false }
        return url.path.range(of: #"^/connector/oauth/[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil
    }

    private static func isGeminiRelay(_ value: String) -> Bool {
        value.range(of: #"\Ahttps://oauth-redirect(?:-sandbox|-test)?\.googleusercontent\.com/[ra]/user_bound_custom-mcp-(?:[0-9a-f]{24}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\z"#,
                    options: .regularExpression) != nil
    }

    private static func validPKCE(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9._~-]{43,128}$"#, options: .regularExpression) != nil
    }

    private static func pkceChallenge(_ verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func randomToken(bytes: Int) -> String {
        var buffer = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, buffer.count, &buffer)
        return Data(buffer).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func secureRandomToken(bytes: Int) -> String? {
        var buffer = [UInt8](repeating: 0, count: bytes)
        guard SecRandomCopyBytes(kSecRandomDefault, buffer.count, &buffer) == errSecSuccess else { return nil }
        return Data(buffer).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func sha256(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ah = Array(SHA256.hash(data: Data(a.utf8)))
        let bh = Array(SHA256.hash(data: Data(b.utf8)))
        var diff: UInt8 = 0
        for i in ah.indices { diff |= ah[i] ^ bh[i] }
        return diff == 0
    }

    private static func htmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }; return try body()
    }
}


enum NeoYOAuthRedirectError: LocalizedError {
    case invalidURL, capacity, invalidConfiguration
    var errorDescription: String? {
        switch self {
        case .invalidURL: "OAuth callback must be an exact HTTPS URL with a DNS hostname and non-root path, without query, fragment, or wildcard"
        case .capacity: "OAuth callback limit (64) reached"
        case .invalidConfiguration: "Invalid OAuth callback configuration; refusing to use it"
        }
    }
}

/// Operator-managed exact HTTPS callbacks for remote OAuth MCP clients.
/// Kept separate from active token state so setup changes take effect immediately.
struct NeoYOAuthRedirectStore: Sendable {
    private struct Document: Codable {
        var version = 1
        var redirects: [String] = []
    }

    private static let fileLock = NSLock()
    private let file: URL
    init(directory: URL) {
        file = directory.appendingPathComponent("oauth-redirects.json")
    }

    func list() throws -> [String] {
        try Self.fileLock.withLock { try read().redirects }
    }

    @discardableResult
    func add(_ uri: String) throws -> [String] {
        guard Self.valid(uri) else {
            throw NeoYOAuthRedirectError.invalidURL
        }
        return try Self.fileLock.withLock {
            var doc = try read()
            if !doc.redirects.contains(uri) {
                guard doc.redirects.count < 64 else { throw NeoYOAuthRedirectError.capacity }
                doc.redirects.append(uri)
                doc.redirects.sort()
                try write(doc)
            }
            return doc.redirects
        }
    }

    @discardableResult
    func remove(_ uri: String) throws -> [String] {
        return try Self.fileLock.withLock {
            var doc = try read()
            let oldCount = doc.redirects.count
            doc.redirects.removeAll { $0 == uri }
            if doc.redirects.count != oldCount { try write(doc) }
            return doc.redirects
        }
    }

    private func read() throws -> Document {
        guard FileManager.default.fileExists(atPath: file.path) else { return Document() }
        let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
        guard document.version == 1, document.redirects.count <= 64,
              Set(document.redirects).count == document.redirects.count,
              document.redirects.allSatisfy(Self.valid) else {
            throw NeoYOAuthRedirectError.invalidConfiguration
        }
        return document
    }

    private func write(_ doc: Document) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(doc).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private static func valid(_ value: String) -> Bool {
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
