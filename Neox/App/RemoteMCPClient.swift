import Foundation
import Security
import SwiftUI
import CryptoKit
import Network

/// Phone-side client of the existing authenticated Neo Remote MCP gateway.
/// No second SSH listener or public control server is created.
@MainActor
final class RemoteMCPClient: ObservableObject {
    static let shared = RemoteMCPClient()
    /// Candidate Desktop sessions must never rewrite the active Master or
    /// its address while the user is just inspecting a nearby Mac.
    private var persistSelection = true
    struct SavedMac: Codable, Identifiable, Equatable {
        let url: String
        var name: String { URL(string: url)?.host ?? url }
        var id: String { url }
    }

    @Published private(set) var savedMacs: [SavedMac] = []
    @Published private(set) var selectedMasterName = UserDefaults.standard.string(forKey: "neox.selectedMasterName") ?? "Neo Master"
    @Published var endpoint = UserDefaults.standard.string(forKey: "remoteMCPURL") ?? ""
    @Published var connected = false
    @Published var busy = false
    @Published var error: String?
    @Published var terminalOutput = ""

    private var terminalTool = ""
    private var sessionID: String?
    private var sessionGeneration = 0
    private var cursor = 0
    private var terminalPollInFlight = false
    private var requestID = 0
    private var connectionAttempt = UUID()
    // One explicit first-party hostname retirement, NEVER generic redirect or
    // Bonjour-driven cross-origin credential transfer.
    static let retiredNeoEndpoint = "https://neoy.qili2.com/mcp"
    static let canonicalNeoEndpoint = "https://my.neo.qili2.com/mcp"
    private static let migrationKey = "neox.retiredNeoMasterMigratedV1"

    static func isRetiredNeoEndpoint(_ raw: String) -> Bool {
        guard let origin = try? NeoMobileOAuth.origin(for: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let components = URLComponents(string: origin),
              components.port == nil || components.port == 443,
              let host = components.host else { return false }
        return ["neoy.qili2.com", "neo.qili2.com"].contains(host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))
    }

    /// Update only local nonsecret preferences. Old OAuth issuers are revoked
    /// by Neo.app, so DO NOT copy bearer/refresh tokens between origins.
    @discardableResult
    static func migrateRetiredNeoPreferences(_ defaults: UserDefaults) -> Bool {
        let current = canonicalNeoEndpoint
        var changed = false
        if let saved = defaults.string(forKey: "remoteMCPURL"), isRetiredNeoEndpoint(saved) {
            defaults.set(current, forKey: "remoteMCPURL")
            changed = true
        }
        if var known = defaults.dictionary(forKey: "neox.knownMastersV1") as? [String: String] {
            for (name, value) in known where isRetiredNeoEndpoint(value) {
                known[name] = current
                changed = true
            }
            if changed { defaults.set(known, forKey: "neox.knownMastersV1") }
        }
        if let history = defaults.stringArray(forKey: "remoteMCPHistoryV1") {
            var seen = Set<String>()
            let filtered = history.map { isRetiredNeoEndpoint($0) ? current : $0 }
                .filter { seen.insert($0).inserted }
            if filtered != history { defaults.set(filtered, forKey: "remoteMCPHistoryV1"); changed = true }
        }
        if changed { defaults.set(true, forKey: migrationKey) }
        return changed
    }

    var masterNeedsNewAuthorization: Bool {
        endpoint == Self.canonicalNeoEndpoint &&
            UserDefaults.standard.bool(forKey: Self.migrationKey)
    }

    /// Read-back is required in addition to MCP auth, because Chat and Jobs
    /// have independent REST backends. Clear the migration banner only when
    /// both are reachable with the canonical issuer's own credential.
    func verifyCanonicalBackendRoutes() async throws {
        guard endpoint == Self.canonicalNeoEndpoint, connected else { throw RemoteError.missingCredential }
        let rest = try unifiedGatewayREST()
        let chat = try await rest.json("GET", path: "/orchestrator-chat/health")
        guard chat["ready"] as? Bool == true else { throw GatewayRESTError.invalidResponse }
        let jobs = try await rest.json("GET", path: "/relay/api/mobile/jobs",
            query: [URLQueryItem(name: "offset", value: "0"), URLQueryItem(name: "limit", value: "1")])
        guard jobs["jobs"] is [[String:Any]] else { throw GatewayRESTError.invalidResponse }
    }

    func confirmCanonicalMasterRestored() {
        guard persistSelection, endpoint == Self.canonicalNeoEndpoint, connected else { return }
        UserDefaults.standard.removeObject(forKey: Self.migrationKey)
        objectWillChange.send()
    }

    private let legacyCredentialKey = "com.neox.app.remote-mcp-token"
    private let savedMacsKey = "remoteMCPHistoryV1"
    private let namedMastersKey = "neox.knownMastersV1"
    private var bearer = ""
    private var oauthGrant: NeoMobileOAuthGrant?
    private var oauthFlight: (id: UUID, endpoint: String, revision: UUID, task: Task<NeoMobileOAuthGrant, Error>)?
    private var attemptedEnrollment: Set<String> = []
    private var credentialGeneration = UUID()
    private var credentialRevisions: [String:UUID] = [:]
    private var localEndpoint: String?
    private var activeEndpoint: String?
    private var remoteToolNames: [String] = []
    private let nodePinsKey = "neox.verifiedNodePinsV1"
    private var verifiedNode: (endpoint: String, id: String)?
    private var identityFlight: Task<Void, Error>?
    private var identityFlightName: String?
    private var identityFlightID: UUID?
    private var pinnedNodeID: String? {
        (UserDefaults.standard.dictionary(forKey: nodePinsKey) as? [String: String])?[selectedMasterName]
    }
    private func pinNode(_ id: String) {
        var pins = UserDefaults.standard.dictionary(forKey: nodePinsKey) as? [String: String] ?? [:]
        pins[selectedMasterName] = id
        UserDefaults.standard.set(pins, forKey: nodePinsKey)
    }

    /// Only a freshly verified HTTPS origin may use an identity-scoped Mac login.
    var desktopCredentialKey: String? {
        guard let verifiedNode, verifiedNode.endpoint == endpoint, verifiedNode.id == pinnedNodeID else { return nil }
        return "node:" + verifiedNode.id
    }

    var hasSavedDesktopLogin: Bool {
        if let id = pinnedNodeID, MacScreenCredentials.load(for: "node:" + id) != nil { return true }
        return MacScreenCredentials.load(for: endpoint) != nil
    }

    func desktopLoginForSettings() -> (username: String, password: String)? {
        if let id = pinnedNodeID, let saved = MacScreenCredentials.load(for: "node:" + id) { return saved }
        return MacScreenCredentials.load(for: endpoint)
    }

    init(persistSelection: Bool = true) {
        self.persistSelection = persistSelection
        // Correct the actual historic first-party origin before Keychain
        // lookup. Never read the retired issuer's OAuth grant for new host.
        if persistSelection { Self.migrateRetiredNeoPreferences(.standard) }
        endpoint = UserDefaults.standard.string(forKey: "remoteMCPURL") ?? ""
        let urls = UserDefaults.standard.stringArray(forKey: savedMacsKey) ?? []
        savedMacs = urls.map { SavedMac(url: $0) }
        if !endpoint.isEmpty {
            let account = Self.credentialAccount(for: endpoint)
            if persistSelection, Self.readSecret(account: account) == nil,
               let old = Self.readSecret(account: legacyCredentialKey) {
                if (try? Self.saveSecret(old, account: account)) != nil {
                    Self.deleteSecret(account: legacyCredentialKey)
                }
            }
            if !savedMacs.contains(where: { $0.url == endpoint }) {
                savedMacs.insert(SavedMac(url: endpoint), at: 0)
            }
        } else if let first = savedMacs.first {
            endpoint = first.url
        }
        loadSavedCredential(for:endpoint)
    }

    #if DEBUG
    /// Test-only, isolated loopback REST fixture. Never reads or persists
    /// production iPhone credentials, and is absent from release builds.
    init(testEndpoint: String, testBearer: String) {
        endpoint = testEndpoint
        activeEndpoint = testEndpoint
        bearer = testBearer
    }
    #endif

    var hasCredential: Bool { !bearer.isEmpty }
    var hasConfiguredAddress: Bool { !endpoint.isEmpty }
    var usingLAN: Bool { activeEndpoint?.hasPrefix("http://") == true }

    func preferPublicForDesktop() {
        activeEndpoint = endpoint
    }

    /// Keep the saved HTTPS identity; a local address is only a transport hint.
    func useLocalEndpoint(ip: String?, port: UInt16?) {
        guard let ip, let port, IPv4Address(ip) != nil,
              ip != "127.0.0.1" else {
            localEndpoint = nil
            return
        }
        localEndpoint = "http://\(ip):\(port)/mcp"
    }

    /// The Bonjour-selected Mac is the only authority for Remote Mac selection.
    /// Never send an existing access code to a newly advertised URL: Bonjour
    /// announcements are unauthenticated and must not authorize secret transfer.
    func selectMaster(name: String, advertisedURL: String?, advertisedNodeID: String? = nil) {
        guard !name.isEmpty else { return }
        let selectionChanged = selectedMasterName != name
        if selectionChanged { verifiedNode = nil }
        var known = UserDefaults.standard.dictionary(forKey: namedMastersKey) as? [String: String] ?? [:]
        let firstBinding = persistSelection && selectedMasterName == "Neo Master" && known.isEmpty
        if firstBinding, !endpoint.isEmpty { known[name] = endpoint }
        selectedMasterName = name
        if persistSelection { UserDefaults.standard.set(name, forKey: "neox.selectedMasterName") }
        // Bonjour may still advertise the retired URL. Never reconnect to
        // it or send the previously issued bearer to a different origin.
        if known[name].map(Self.isRetiredNeoEndpoint) == true {
            known[name] = Self.canonicalNeoEndpoint
            if persistSelection { UserDefaults.standard.set(known, forKey: namedMastersKey) }
        }
        let advertised = (pinnedNodeID == nil || advertisedNodeID == pinnedNodeID)
            ? advertisedURL.flatMap(Self.validEndpoint) : nil
        let paired = known[name].flatMap(Self.validEndpoint).flatMap { hasSavedCredential(for: $0) ? $0 : nil }
        // Keep a legacy pairing long enough to obtain its authenticated identity.
        // Once pinned, discovery may propose a new origin; its own bearer and
        // signed proof must succeed before any desktop password is released.
        let target = Self.preferredEndpoint(paired: paired, advertised: advertised,
                                           fallback: known[name] ?? (firstBinding ? endpoint : ""),
                                           hasNodePin: pinnedNodeID != nil)
        guard !target.isEmpty else {
            endpoint = ""
            activeEndpoint = nil
            localEndpoint = nil
            loadSavedCredential(for:"")
            disconnect()
            return
        }
        if target != endpoint {
            endpoint = target
            activeEndpoint = nil
            loadSavedCredential(for:target)
            connected = false
        }
        if pinnedNodeID == nil || known[name] == target {
            known[name] = target
            if persistSelection {
                UserDefaults.standard.set(known, forKey: namedMastersKey)
                UserDefaults.standard.set(target, forKey: "remoteMCPURL")
            }
        } else if let previous = known[name], persistSelection {
            UserDefaults.standard.set(previous, forKey: "neox.retiredNodeAddress." + name)
        }
    }

    static func preferredEndpoint(paired: String?, advertised: String?, fallback: String,
                                  hasNodePin: Bool = false) -> String {
        // The new origin's credential and identity are independently verified.
        // An unpinned legacy pairing is retained only for the initial migration.
        hasNodePin ? (advertised ?? paired ?? fallback) : (paired ?? advertised ?? fallback)
    }

    /// Discover the signed canonical URL through the authenticated gateway.
    /// No token from one origin is sent to another origin.
    func refreshNodeIdentity() async throws {
        let name = selectedMasterName
        if let flight = identityFlight, identityFlightName == name {
            try await flight.value
            return
        }
        // A selection change may occur while a prior network request finishes.
        // Its response cannot mutate the new selection.
        let id = UUID()
        identityFlightID = id
        identityFlightName = name
        let task = Task { try await self.resolveNodeIdentity(name: name) }
        identityFlight = task
        defer {
            if identityFlightID == id {
                identityFlight = nil; identityFlightName = nil; identityFlightID = nil
            }
        }
        try await task.value
    }

    private func resolveNodeIdentity(name: String) async throws {
        guard !endpoint.isEmpty else { throw RemoteError.invalidEndpoint }
        let retiredKey = "neox.retiredNodeAddress." + name
        var obsolete = UserDefaults.standard.string(forKey: retiredKey)
        for _ in 0..<2 {
            let selected = endpoint
            let generation = credentialGeneration
            let expectedID = pinnedNodeID
            guard selectedMasterName == name, hasCredential else { throw RemoteError.missingCredential }
            let token = try await currentBearer(enroll: true)
            guard selectedMasterName == name, endpoint == selected, credentialGeneration == generation else {
                throw CancellationError()
            }
            let challenge = UUID().uuidString
            guard var components = URLComponents(string: selected), components.scheme == "https" else {
                throw RemoteError.invalidEndpoint
            }
            components.path = "/mobile/node-identity"
            components.queryItems = [URLQueryItem(name: "challenge", value: challenge)]
            guard let url = components.url else { throw RemoteError.invalidEndpoint }
            var request = URLRequest(url: url)
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 12
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.urlCache = nil
            let session = URLSession(configuration: config, delegate: NeoMobileOAuthNoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (bytes, response) = try await session.data(for: request)
            guard !Task.isCancelled, selectedMasterName == name, endpoint == selected,
                  credentialGeneration == generation else { throw CancellationError() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw RemoteError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            let proof = try JSONDecoder().decode(MobileNodeIdentity.self, from: bytes)
            try proof.verify(challenge: challenge, pinnedID: expectedID)
            guard let canonical = Self.validEndpoint(proof.remoteURL) else { throw RemoteError.invalidEndpoint }
            pinNode(proof.nodeId)
            let nodeKey = "node:" + proof.nodeId
            // Existing endpoint-scoped login is migrated only after its own
            // authenticated signed identity has been verified.
            if let legacy = MacScreenCredentials.load(for: selected) {
                if MacScreenCredentials.load(for: nodeKey) == nil {
                    try MacScreenCredentials.save(username: legacy.username, password: legacy.password, for: nodeKey)
                }
                MacScreenCredentials.delete(for: selected)
            }
            verifiedNode = (selected, proof.nodeId)
            if canonical == selected {
                var known = UserDefaults.standard.dictionary(forKey: namedMastersKey) as? [String: String] ?? [:]
                known[name] = canonical
                if persistSelection { UserDefaults.standard.set(known, forKey: namedMastersKey) }
                rememberCurrentMac()
                if let obsolete, obsolete != selected, persistSelection {
                    Self.deleteSecret(account: Self.oauthAccount(for: obsolete))
                    Self.deleteSecret(account: Self.credentialAccount(for: obsolete))
                    savedMacs.removeAll { $0.url == obsolete }
                    UserDefaults.standard.set(savedMacs.map(\.url), forKey: savedMacsKey)
                    UserDefaults.standard.removeObject(forKey: retiredKey)
                }
                return
            }
            // An authenticated server may declare a different current URL.
            // Move the selection, never the issuer-bound bearer.
            obsolete = selected
            if persistSelection { UserDefaults.standard.set(selected, forKey: retiredKey) }
            endpoint = canonical
            activeEndpoint = nil
            localEndpoint = nil
            verifiedNode = nil
            loadSavedCredential(for: canonical)
            disconnect()
            var known = UserDefaults.standard.dictionary(forKey: namedMastersKey) as? [String: String] ?? [:]
            known[name] = canonical
            if persistSelection {
                UserDefaults.standard.set(known, forKey: namedMastersKey)
                UserDefaults.standard.set(canonical, forKey: "remoteMCPURL")
            }
        }
        throw RemoteError.invalidEndpoint
    }

    func hasSavedCredential(for raw: String) -> Bool {
        guard let normalized = Self.validEndpoint(raw) else { return false }
        if normalized == endpoint && hasCredential { return true }
        return Self.loadGrant(for: normalized) != nil ||
            Self.readSecret(account: Self.credentialAccount(for: normalized))?.isEmpty == false
    }

    private static func validEndpoint(_ raw: String) -> String? {
        // Retired first-party address is no longer a valid target even for
        // manually selected history or stale Bonjour advertisements.
        guard !isRetiredNeoEndpoint(raw) else { return nil }
        guard let origin = try? NeoMobileOAuth.origin(for: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return origin + "/mcp"
    }
    var isTerminalActive: Bool { sessionID != nil }
    var hasTerminalTool: Bool { !terminalTool.isEmpty }

    func openVNCTunnel() async throws -> VNCLoopbackRelay {
        guard hasConfiguredAddress, !bearer.isEmpty, desktopCredentialKey != nil else {
            throw RemoteError.nodeIdentityMismatch
        }
        let selected = endpoint, generation = credentialGeneration
        let token = try await currentBearer()
        guard endpoint == selected, credentialGeneration == generation, desktopCredentialKey != nil else {
            throw RemoteError.nodeIdentityMismatch
        }
        guard var components = URLComponents(string: selected), components.scheme == "https" else {
            throw RemoteError.invalidEndpoint
        }
        components.scheme = "wss"
        components.path = "/vnc"
        guard let url = components.url else { throw RemoteError.invalidEndpoint }
        return try await VNCLoopbackRelay.start(url: url, token: token)
    }

    /// Feature routes share the configured Neo Remote host and HTTPS gateway.
    /// Use WSS only for streaming endpoints such as VNC.
    func remoteURL(path: String, scheme: String = "https") throws -> URL {
        guard path.hasPrefix("/"), !path.hasPrefix("//"),
              !path.contains("?"), !path.contains("#"),
              let source = URL(string: oauthGrant == nil ? (activeEndpoint ?? endpoint) : endpoint),
              var components = URLComponents(url: source, resolvingAgainstBaseURL: false)
        else { throw RemoteError.invalidEndpoint }
        components.scheme = scheme
        components.path = path
        components.query = nil
        guard let result = components.url else { throw RemoteError.invalidEndpoint }
        return result
    }

    func saveConfiguration(url: String, token: String) throws {
        guard let normalized = Self.validEndpoint(url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw RemoteError.invalidEndpoint
        }
        // Validate the candidate without mutating the currently selected
        // credential. A rejected re-pair must never mix credentials/origins.
        guard !token.isEmpty || hasSavedCredential(for: normalized) else { throw RemoteError.missingCredential }
        if !token.isEmpty {
            credentialRevisions[normalized]=UUID()
            try Self.saveSecret(token, account: Self.credentialAccount(for: normalized))
            if let old=Self.loadGrant(for:normalized) { Task { try? await NeoMobileOAuth.revoke(old) } }
            Self.deleteSecret(account:Self.oauthAccount(for:normalized))
            attemptedEnrollment.remove(normalized)
            loadSavedCredential(for:normalized)
        } else if normalized != endpoint {
            loadSavedCredential(for:normalized)
        }
        guard !bearer.isEmpty else { throw RemoteError.missingCredential }
        endpoint = normalized
        activeEndpoint = nil
        if persistSelection {
            UserDefaults.standard.set(normalized, forKey: "remoteMCPURL")
            var known = UserDefaults.standard.dictionary(forKey: namedMastersKey) as? [String: String] ?? [:]
            known[selectedMasterName] = normalized
            UserDefaults.standard.set(known, forKey: namedMastersKey)
        }
        connected = false
    }

    func useSavedMac(_ mac: SavedMac) {
        guard let verified = Self.validEndpoint(mac.url) else { return }
        endpoint = verified
        activeEndpoint = nil
        loadSavedCredential(for:verified)
        connected = false
        error = nil
    }

    private func rememberCurrentMac() {
        savedMacs.removeAll { $0.url == endpoint }
        savedMacs.insert(SavedMac(url: endpoint), at: 0)
        if persistSelection {
            UserDefaults.standard.set(savedMacs.map(\.url), forKey: savedMacsKey)
            UserDefaults.standard.set(endpoint, forKey: "remoteMCPURL")
        }
    }

    func disconnect() {
        connectionAttempt = UUID()
        busy = false
        connected = false
        terminalTool = ""
    }

    func forgetCredential() async {
        // A candidate preview is not allowed to revoke or erase a credential
        // while the active Master still owns it.
        guard persistSelection else {
            error = "Close this preview before forgetting a Master."
            return
        }
        let selected=endpoint,generation=credentialGeneration
        busy=true
        defer{busy=false}
        if let flight=oauthFlight,flight.endpoint==selected{
            _=try? await flight.task.value
        }
        guard endpoint==selected,credentialGeneration==generation else{return}
        if let old=Self.loadGrant(for:selected){
            do{try await NeoMobileOAuth.revoke(old)}
            catch{self.error="Cannot revoke the saved device credential: "+error.localizedDescription;return}
        }
        guard endpoint==selected,credentialGeneration==generation else{return}
        MacScreenCredentials.delete(for: endpoint)
        if let id = pinnedNodeID { MacScreenCredentials.delete(for: "node:" + id) }
        var pins = UserDefaults.standard.dictionary(forKey: nodePinsKey) as? [String: String] ?? [:]
        pins.removeValue(forKey: selectedMasterName)
        UserDefaults.standard.set(pins, forKey: nodePinsKey)
        UserDefaults.standard.removeObject(forKey: "neox.retiredNodeAddress." + selectedMasterName)
        credentialRevisions[endpoint]=UUID()
        Self.deleteSecret(account: Self.oauthAccount(for:endpoint))
        Self.deleteSecret(account: Self.credentialAccount(for: endpoint))
        savedMacs.removeAll { $0.url == endpoint }
        UserDefaults.standard.set(savedMacs.map(\.url), forKey: savedMacsKey)
        var known = UserDefaults.standard.dictionary(forKey: namedMastersKey) as? [String: String] ?? [:]
        known.removeValue(forKey: selectedMasterName)
        UserDefaults.standard.set(known, forKey: namedMastersKey)
        endpoint = ""
        loadSavedCredential(for:endpoint)
        UserDefaults.standard.set(endpoint, forKey: "remoteMCPURL")
        disconnect()
    }

    @discardableResult
    func connect() async -> Bool {
        let attempt = UUID()
        connectionAttempt = attempt
        let selected = endpoint
        let generation = credentialGeneration
        busy = true
        error = nil
        defer { if connectionAttempt == attempt { busy = false } }
        do {
            // Existing paired Mobile devices can migrate the saved Master
            // access code using the same OAuth PKCE flow, without prompting.
            _ = try await currentBearer(enroll:true)
            guard !Task.isCancelled, connectionAttempt == attempt, endpoint == selected,
                  credentialGeneration == generation else { return false }
            let result = try await rpc(method: "tools/list", params: [:])
            guard !Task.isCancelled, connectionAttempt == attempt, endpoint == selected,
                  credentialGeneration == generation else { return false }
            let tools = result["tools"] as? [[String: Any]] ?? []
            let names = tools.compactMap { $0["name"] as? String }
            remoteToolNames = names
            // Federated Core tools keep their provider-defined names.
            terminalTool = names.first { $0 == "terminal" || $0.hasSuffix(".terminal") || $0 == "neo_terminal" } ?? ""
            connected = true
            rememberCurrentMac()
            // Device registration is part of connecting to a verified Master.
            // APNs credentials may arrive later and update this same record.
            Task { [weak self] in try? await self?.registerDevice() }
            return true
        } catch {
            guard !Task.isCancelled, connectionAttempt == attempt, endpoint == selected,
                  credentialGeneration == generation else { return false }
            connected = false
            self.error = error.localizedDescription
            return false
        }
    }

    /// Start an explicit Mac-approved OAuth enrollment on the selected HTTPS origin.
    /// Bonjour data is never used as an authorization header or credential source.
    func pairWithMacApproval(onVerificationCode: @MainActor @Sendable (String) -> Void) async throws {
        let selected = endpoint
        let masterName = selectedMasterName
        let generation = credentialGeneration
        guard !selected.isEmpty, (try? NeoMobileOAuth.origin(for: selected)) != nil else {
            throw RemoteError.invalidEndpoint
        }
        guard !Task.isCancelled else { throw CancellationError() }
        let grant = try await NeoMobileOAuth.pairWithMacApproval(
            endpoint: selected, deviceID: Self.persistentDeviceID(),
            isCurrent: { self.endpoint == selected && self.selectedMasterName == masterName && self.credentialGeneration == generation },
            onVerificationCode: onVerificationCode
        )
        guard !Task.isCancelled, endpoint == selected, selectedMasterName == masterName,
              credentialGeneration == generation, grant.origin == (try NeoMobileOAuth.origin(for: selected)) else {
            try? await NeoMobileOAuth.revoke(grant)
            throw CancellationError()
        }
        let revision = UUID()
        credentialRevisions[selected] = revision
        let encoded = try JSONEncoder().encode(grant)
        try Self.saveSecret(String(decoding: encoded, as: UTF8.self), account: Self.oauthAccount(for: selected))
        Self.deleteSecret(account: Self.credentialAccount(for: selected))
        guard endpoint == selected, selectedMasterName == masterName, credentialGeneration == generation else {
            Self.deleteSecret(account: Self.oauthAccount(for: selected))
            throw CancellationError()
        }
        oauthGrant = grant
        bearer = grant.accessToken
        activeEndpoint = selected
        connected = false
        let success = await connect()
        guard endpoint == selected, selectedMasterName == masterName, credentialGeneration == generation else {
            throw CancellationError()
        }
        guard success else { throw RemoteError.missingCredential }
        do {
            try await verifyCanonicalBackendRoutesIfNeeded()
            guard endpoint == selected, selectedMasterName == masterName, credentialGeneration == generation else {
                throw CancellationError()
            }
        } catch {
            disconnect()
            throw error
        }
    }

    private func verifyCanonicalBackendRoutesIfNeeded() async throws {
        if masterNeedsNewAuthorization { try await verifyCanonicalBackendRoutes() }
    }

    func startTerminal() async {
        guard !terminalTool.isEmpty else { return }
        let generation = sessionGeneration
        busy = true
        defer { busy = false }
        do {
            let result = try await call(terminalTool, ["command": "start", "args": [
                "command": "/bin/zsh", "args": ["-i"], "cols": 80, "rows": 26,
                "label": "NeoX Remote"
            ]])
            guard let id = result["session_id"] as? String ?? result["sessionId"] as? String else {
                throw RemoteError.invalidResponse
            }
            if generation != sessionGeneration {
                _ = try? await call(terminalTool, [
                    "command": "close", "args": ["session_id": id]
                ])
                return
            }
            sessionID = id
            cursor = 0
            terminalOutput = ""
            await pollTerminal()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func sendTerminal(_ input: String) async {
        guard let sessionID else { return }
        do {
            _ = try await call(terminalTool, [
                "command": "write", "args": ["session_id": sessionID, "data": input]
            ])
            await pollTerminal()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func pollTerminal() async {
        guard let sessionID, !terminalPollInFlight else { return }
        terminalPollInFlight = true
        defer { terminalPollInFlight = false }
        do {
            let result = try await call(terminalTool, [
                "command": "read",
                "args": ["session_id": sessionID, "cursor": cursor, "wait_ms": 0]
            ])
            if let output = result["text"] as? String ?? result["data"] as? String ?? result["output"] as? String {
                terminalOutput += output
            }
            if let next = result["nextCursor"] as? Int ?? result["next_cursor"] as? Int { cursor = next }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func closeTerminal() async {
        sessionGeneration += 1
        guard let sessionID else { return }
        self.sessionID = nil
        do {
            _ = try await call(terminalTool, [
                "command": "close", "args": ["session_id": sessionID]
            ])
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func call(_ name: String, _ args: [String: Any]) async throws -> [String: Any] {
        let response = try await rpc(method: "tools/call", params: ["name": name, "arguments": args])
        let blocks = response["content"] as? [[String: Any]] ?? []
        if response["isError"] as? Bool == true {
            throw RemoteError.toolFailure(blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"))
        }
        if let structured = response["structuredContent"] as? [String: Any] {
            return structured
        }
        if let text = blocks.compactMap({ $0["text"] as? String }).first,
           let data = text.data(using: .utf8),
           let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return dictionary
        }
        return response
    }

    private var chatGatewayProvider: String {
        #if DEBUG
        // Test builds may explicitly opt in to an isolated staging provider.
        // Production builds always use the canonical federated MCP.
        if ProcessInfo.processInfo.arguments.contains("-neo-chat-staging") {
            return "mcp.chat-gateway-staging"
        }
        #endif
        return "mcp.chat-gateway"
    }

    /// The Chat tab uses the existing saved authenticated HTTPS Master, never a
    /// second listener or credentials copied from a Bonjour discovery result.
    func relayJobs(offset: Int = 0, limit: Int = RelayJobsPage.pageSize) async throws -> RelayJobsPage {
        let result: [String: Any]
        if let direct = try await relayREST("GET", path: "/relay/api/mobile/jobs", query: [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit))]) {
            // REST uses null as its terminal page cursor. The view's typed
            // cursor uses total for that same terminal state.
            var normalized = direct
            if direct["nextOffset"] is NSNull { normalized["nextOffset"] = direct["total"] }
            result = normalized
        } else {
            result = try await callAuthenticatedTool(chatGatewayProvider, [
                "command": "chat_jobs", "args": ["limit": limit, "offset": offset]
            ])
        }
        guard let rows = result["jobs"] as? [[String: Any]],
              let total = result["total"] as? Int, total >= 0,
              let nextOffset = result["nextOffset"] as? Int,
              nextOffset >= 0, nextOffset <= total,
              let hasMore = result["hasMore"] as? Bool,
              hasMore == (nextOffset < total),
              (nextOffset >= offset || !hasMore),
              rows.count <= limit else {
            throw RemoteError.invalidResponse
        }
        return RelayJobsPage(jobs: rows.compactMap { RelayJob(wire: $0) },
                             total: total, nextOffset: nextOffset, hasMore: hasMore)
    }

    /// Task titles are a distinct sanitized read-only Relay view. Never
    /// transfer prompts, private file paths, objectives or task artifacts.
    func relayJobTasks(_ job: RelayJob) async throws -> [String: String] {
        let result = try await unifiedGatewayREST().json("GET", path: "/relay/api/mobile/job-tasks",
            query: [URLQueryItem(name: "id", value: job.id), URLQueryItem(name: "repo", value: job.repository)])
        guard result["jobId"] as? String == job.id,
              result["repository"] as? String == job.repository,
              let tasks = result["tasks"] as? [[String: Any]], tasks.count <= 500 else {
            throw RemoteError.invalidResponse
        }
        var titles: [String: String] = [:]
        for task in tasks {
            guard let id = task["id"] as? String,
                  let title = task["title"] as? String,
                  !id.isEmpty, id.count <= 64, !title.isEmpty, title.count <= 160 else {
                throw RemoteError.invalidResponse
            }
            titles[id] = title
        }
        return titles
    }

    /// The selected Master's canonical, credential-redacted Dashboard events are the only history source.
    func relayJobActivity(_ job: RelayJob) async throws -> [RelayJobActivityEvent] {
        let rows = try await unifiedGatewayREST().jsonArray("GET", path: "/relay/api/events", query: [
            URLQueryItem(name: "job", value: job.id),
            URLQueryItem(name: "repo", value: job.repository),
            URLQueryItem(name: "limit", value: "60")
        ])
        guard let events = RelayJobActivityEvent.canonicalHistory(rows, jobID: job.id) else {
            throw RemoteError.invalidResponse
        }
        return events
    }

    /// Relay's Graph-owned cancellation must reach durable CANCELLED before
    /// this method returns a success; a request acknowledgement is insufficient.
    func cancelRelayJob(_ job: RelayJob) async throws -> RelayJob {
        guard job.canCancel else { throw RelayJobCancellationError.unsupported }
        let result: [String: Any]
        if let direct = try await relayREST("POST", path: "/relay/api/mobile/job-cancel",
                                        body: ["id": job.id, "repository": job.repository]) {
            result = direct
        } else {
            result = try await callAuthenticatedTool(chatGatewayProvider, [
                "command": "chat_job_cancel", "args": ["repository": job.repository, "jobId": job.id]
            ])
        }
        guard result["status"] as? String == "cancelled",
              result["repository"] as? String == job.repository,
              result["id"] as? String == job.id else {
            throw RelayJobCancellationError.unconfirmed
        }
        var receipt = result
        receipt["status"] = "CANCELLED"
        guard let confirmed = RelayJob(wire: receipt), confirmed.lifecycle == .cancelled else {
            throw RelayJobCancellationError.unconfirmed
        }
        return confirmed
    }

    /// Fetch only scoped chart facts using the current authenticated Master.
    func relayJobJEL(_ job: RelayJob) async throws -> RelayJELPayload {
        guard job.canOpenJEL else { throw RemoteError.invalidResponse }
        let selected = endpoint, generation = credentialGeneration
        let receipt = try await unifiedGatewayREST().json("GET", path: "/relay/api/mobile/job-jel", query: [
            URLQueryItem(name: "id", value: job.id), URLQueryItem(name: "repo", value: job.repository)
        ])
        guard endpoint == selected, credentialGeneration == generation else { throw RemoteError.missingCredential }
        return try RelayJELPayload(wire: receipt, job: job)
    }

    /// Pause/recover use only the narrow authenticated endpoint and durable readback.
    func performRelayJobPauseAction(_ action: RelayJobPauseAction, job: RelayJob) async throws -> RelayJob {
        guard action.allowed(job) else { throw RelayJobCancellationError.unsupported }
        let result = try await unifiedGatewayREST().json("POST", path: "/relay/api/mobile/\(action.endpoint)",
            body: ["id": job.id, "repository": job.repository])
        guard result["pausable"] is Bool, result["recoverable"] is Bool,
              let receipt = RelayJob(wire: result), receipt.id == job.id,
              receipt.repository == job.repository, action.confirms(receipt) else {
            throw RelayJobCancellationError.unconfirmed
        }
        return receipt
    }

    /// A legacy gateway returns 404 and remains usable. Never fall back
    /// after an authorization error, mutation failure or uncertain receipt.
    private func relayREST(_ method: String, path: String, query: [URLQueryItem] = [],
                           body: [String: Any]? = nil) async throws -> [String: Any]? {
        do {
            let rest = try unifiedGatewayREST()
            return try await rest.json(method, path: path, query: query, body: body)
        } catch GatewayRESTError.http(404) {
            return nil
        }
    }

    /// REST routes use the SAME selected Master credential as MCP.
    /// No independently discovered host or redirect may receive this token.
    func unifiedGatewayREST() throws -> UnifiedGatewayREST {
        let selected = endpoint, generation=credentialGeneration
        let scheme = oauthGrant == nil && (activeEndpoint ?? endpoint).hasPrefix("http://") ? "http" : "https"
        let url=try remoteURL(path:"/",scheme:scheme)
        return try UnifiedGatewayREST(origin:url,token:bearer,credentialProvider:{[weak self] in
            guard let self,self.endpoint==selected,self.credentialGeneration==generation else{throw RemoteError.missingCredential}
            let token=try await self.currentBearer()
            guard self.endpoint==selected,self.credentialGeneration==generation,
                self.oauthGrant==nil || url.scheme=="https" else{throw RemoteError.missingCredential}
            return token
        })
    }

    func chatGatewayFeed() async throws -> [ChatGatewayItem] {
        let result = try await callAuthenticatedTool(chatGatewayProvider, [
            "command": "chat_feed", "args": ["limit": 100]
        ])
        guard let items = result["items"] as? [[String: Any]] else {
            throw RemoteError.invalidResponse
        }
        return try items.map { try ChatGatewayItem(wire: $0) }
    }

    func chatGatewayHeadBound() async throws -> Bool {
        let result = try await callAuthenticatedTool(chatGatewayProvider, [
            "command": "chat_head", "args": [:]
        ])
        guard let bound = result["bound"] as? Bool else { throw RemoteError.invalidResponse }
        return bound
    }

    /// Queued submission is not a ChatGPT response. The orchestrator reports
    /// replies explicitly through chat_report, which the Chat tab then fetches.
    func sendChatGatewayMessage(_ text: String, requestID: String,
                                attachments: [ChatLocalAttachment] = []) async throws {
        let chunkSize = 128 * 1024
        for attachment in attachments {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: attachment.path))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard bytes.count == attachment.size, digest == attachment.sha256,
                  bytes.count > 0, bytes.count <= 12 * 1024 * 1024 else {
                throw RemoteError.toolFailure("Local attachment changed before sending")
            }
            let chunks = (bytes.count + chunkSize - 1) / chunkSize
            for index in 0..<chunks {
                let start = index * chunkSize
                let end = min(bytes.count, start + chunkSize)
                let receipt = try await callAuthenticatedTool(chatGatewayProvider, [
                    "command": "chat_upload",
                    "args": [
                        "requestId": requestID,
                        "attachmentId": attachment.id,
                        "name": attachment.name,
                        "chunkIndex": index,
                        "chunkCount": chunks,
                        "contentBase64": Data(bytes[start..<end]).base64EncodedString(),
                        "size": attachment.size,
                        "sha256": attachment.sha256,
                    ]
                ])
                guard receipt["attachmentId"] as? String == attachment.id else {
                    throw RemoteError.invalidResponse
                }
                if index == chunks - 1 && receipt["complete"] as? Bool != true {
                    throw RemoteError.invalidResponse
                }
            }
        }
        let refs: [[String: String]] = attachments.map { ["id": $0.id, "name": $0.name] }
        let receipt = try await callAuthenticatedTool(chatGatewayProvider, [
            "command": "chat_send",
            "args": ["text": text, "requestId": requestID, "attachments": refs]
        ])
        guard receipt["status"] as? String == "submitted",
              receipt["id"] as? String == requestID else {
            throw RemoteError.toolFailure("Neo Master did not confirm queued message submission")
        }
    }

    /// One generic device registration after the Master Access Code is verified.
    /// A refreshed APNs token updates the same device record.
    func registerDevice(deviceID: String? = nil, token: String? = nil,
                        environment: String? = nil) async throws {
        // Status/connect probes run frequently. Do not rewrite the device store
        // every 30 seconds; a token refresh always bypasses this throttle.
        let cacheKey = "neox.deviceRegistration." + Self.credentialAccount(for: endpoint)
        if token == nil && Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: cacheKey) < 3600 {
            return
        }
        var device: [String: Any] = ["deviceId": deviceID ?? Self.persistentDeviceID()]
        if let token, let environment {
            device["token"] = token
            device["environment"] = environment
        }
        let result = try await mobileDeviceREST(body: device)
        guard result["registered"] as? Bool == true else {
            throw RemoteError.toolFailure("Neo Master did not acknowledge device registration")
        }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: cacheKey)
    }

    /// The wrapper is the delivery queue. Only the phone stores review history.
    func acquireMarkcutReviews(requestID: String? = nil, ackIDs: [String] = []) async throws -> [MarkcutReviewRequest] {
        var arguments: [String: Any] = ["deviceId": Self.persistentDeviceID(), "ackIds": ackIDs]
        if let requestID { arguments["requestId"] = requestID }
        let result = try await callAuthenticatedTool("review.preview.acquire", arguments)
        guard let items = result["requests"] as? [[String: Any]] else {
            throw RemoteError.toolFailure("Preview acquisition did not return a request list")
        }
        return try items.enumerated().map { index, dictionary in
            do {
                let bytes = try JSONSerialization.data(withJSONObject: dictionary)
                return try JSONDecoder().decode(MarkcutReviewRequest.self, from: bytes)
            } catch {
                throw RemoteError.toolFailure("Preview request \(index + 1) cannot be decoded: \(error.localizedDescription)")
            }
        }
    }

    private static func persistentDeviceID() -> String {
        let key = "neox.masterDeviceId"
        if let saved = UserDefaults.standard.string(forKey: key), UUID(uuidString: saved) != nil {
            return saved.lowercased()
        }
        let value = (UIDevice.current.identifierForVendor ?? UUID()).uuidString.lowercased()
        UserDefaults.standard.set(value, forKey: key)
        return value
    }

    func acknowledgeAcquiredReviews(_ ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        let result = try await callAuthenticatedTool("review.preview.acquire", [
            "deviceId": Self.persistentDeviceID(), "ackIds": ids
        ])
        guard let acked = result["acked"] as? [String], Set(acked) == Set(ids) else {
            throw RemoteError.toolFailure("Neo Master did not acknowledge acquired reviews")
        }
    }

    /// Review media and feedback always use the saved Master's authenticated
    /// HTTPS gateway. The request list itself is owned and stored by this phone.
    func markcutPreviewMedia(contentHash: String) async throws -> [String: Any] {
        let media = try await callAuthenticatedTool("markcut.preview.media", ["contentHash": contentHash])
        // Load executable video-player JS only from the already trusted Master.
        guard let player = media["playerUrl"] as? String,
              let url = URL(string: player), let gateway = URL(string: endpoint),
              url.scheme == "https", url.host == gateway.host,
              url.path.hasPrefix("/files/markcut/") else {
            throw RemoteError.toolFailure("Master returned an untrusted Markcut player URL")
        }
        return media
    }

    func deliverMarkcutReviewFeedback(request: MarkcutReviewRequest,
                                      feedback: MarkcutReviewFeedback) async throws {
        if request.effectiveDelivery == "event" {
            guard let template = request.eventTemplate else { throw RemoteError.toolsUnavailable }
            let event = try template.event(review: feedback.reviewResult(request: request))
            let receipt = try await callAuthenticatedTool("events", [
                "command": "publish", "args": event
            ])
            guard receipt["published"] as? Bool == true else {
                throw RemoteError.toolFailure("Events MCP did not acknowledge publish")
            }
            return
        }
        // Explicit text reviews use the Agent new-turn route. Legacy callback
        // requests retain their old behavior until their outstanding queue drains.
        let tool = request.delivery == "text" ? "chatgpt" : (request.ownerCallbackTool ?? "")
        guard !tool.isEmpty else { throw RemoteError.toolsUnavailable }
        if tool == "chatgpt" {
            guard let threadID = request.ownerThreadID else { throw RemoteError.toolsUnavailable }
            let message = MarkcutReviewFeedback.chatGPTMessage(request: request, feedback: feedback)
            let receipt = try await callAuthenticatedTool("chatgpt", [
                "command": "turn", "args": ["thread_id": threadID, "message": message,
                                            "mode": "async", "mergeable": false,
                                            "reason": "Neo Mobile video review feedback"]
            ])
            try MarkcutReviewFeedback.requireChatGPTReceipt(receipt)
            return
        }
        let result = try await callAuthenticatedTool(tool, [
            "requestId": request.id,
            "revisionId": request.revisionID,
            "contentHash": request.contentHash,
            "decision": feedback.decision.rawValue,
            "feedback": feedback.feedback,
            "idempotencyKey": feedback.idempotencyKey
        ])
        try MarkcutReviewFeedback.requireAcknowledgement(result)
    }

    /// Generic device registration is protected by the existing Master Access Code.
    private func mobileDeviceREST(path: String = "/mobile/device/register", body: [String: Any]) async throws -> [String: Any] {
        guard let source = URL(string: endpoint), source.scheme == "https", !bearer.isEmpty,
              var components = URLComponents(url: source, resolvingAgainstBaseURL: false) else {
            throw RemoteError.missingCredential
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        guard let url = components.url else { throw RemoteError.invalidEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let selected=endpoint,generation=credentialGeneration
        let token=try await currentBearer()
        guard endpoint==selected,credentialGeneration==generation else{throw RemoteError.missingCredential}
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false
        let session=URLSession(configuration:config,delegate:NeoMobileOAuthNoRedirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        let (data,response)=try await session.data(for:request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RemoteError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RemoteError.invalidResponse
        }
        return result
    }

    struct PersonalSignInCode {
        let digits: String
        let expiresAt: Date
    }

    #if DEBUG && targetEnvironment(simulator)
    private var dotsFixturePosts: [String: String] = [:]

    private func simulatorDotsREST(_ action: NeoMobileRESTRequest) throws -> String {
        let first = String(repeating: "a", count: 48), second = String(repeating: "b", count: 48)
        let agents: [[String: Any]] = [
            ["id": first, "slot": 1, "generation": 1, "title": "Research", "state": "working"],
            ["id": second, "slot": 2, "generation": 2, "title": "Video review", "state": "waiting"]
        ]
        var response: [String: Any]
        if action.route == "/dots-agents", action.method == "GET" { response = ["agents": agents] }
        else {
            guard action.method == "POST", let input = action.data,
                  let tuple = try JSONSerialization.jsonObject(with: input) as? [String: Any],
                  let identity = tuple["seatId"] as? String,
                  let agent = agents.first(where: { $0["id"] as? String == identity }) else {
                throw RemoteError.http(409)
            }
            if action.route == "/dots-thread" {
                var posts: [[String: Any]] = [[
                    "id": String(repeating: "c", count: 48), "role": "assistant", "kind": "question",
                    "text": identity == second ? "What should I review?" : "What should I research?",
                    "at": "2026-12-18T15:11:00Z"
                ]]
                if let text = dotsFixturePosts[identity] {
                    posts.append(["id": String(repeating: "d", count: 48), "role": "user", "kind": "answer",
                                  "text": text, "at": "2026-12-18T15:12:00Z"])
                }
                let pending: Any = dotsFixturePosts[identity] == nil
                    ? ["id": String(repeating: "e", count: 48)] as Any : NSNull()
                response = ["agent": agent, "messages": posts, "pending": pending,
                            "canSteer": dotsFixturePosts[identity] != nil]
            } else if action.route == "/dots-send",
                      tuple["questionId"] as? String == String(repeating: "e", count: 48),
                      let text = tuple["text"] as? String {
                dotsFixturePosts[identity] = text
                response = ["answered": true]
            } else { throw RemoteError.http(404) }
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
    }
    #endif

    var canUseAuthenticatedMobileREST: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-neo-personal-code-ui-fixture") { return true }
        if ProcessInfo.processInfo.arguments.contains("-neo-dots-mobile-ui-fixture") { return true }
        #endif
        guard connected, let grant = oauthGrant,
              let origin = try? NeoMobileOAuth.origin(for: endpoint) else { return false }
        return grant.origin == origin
    }

    var canRequestPersonalSignInCode: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-neo-personal-code-ui-fixture") { return true }
        #endif
        return canUseAuthenticatedMobileREST && endpoint == Self.canonicalNeoEndpoint
    }

    func authenticatedMobileREST(_ action: NeoMobileRESTRequest) async throws -> String {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-neo-dots-mobile-ui-fixture") {
            return try simulatorDotsREST(action)
        }
        if ProcessInfo.processInfo.arguments.contains("-neo-personal-code-ui-fixture") {
            guard action.method == "POST", action.route == "/get-code" else { throw RemoteError.http(404) }
            return #"{"code":"012345","expiresIn":120}"#
        }
        #endif
        guard canUseAuthenticatedMobileREST, let grant = oauthGrant,
              let url = URL(string: grant.origin + action.gatewayPath) else { throw RemoteError.missingCredential }
        let selected = endpoint, generation = credentialGeneration
        let token = try await currentBearer()
        guard endpoint == selected, credentialGeneration == generation, oauthGrant?.origin == grant.origin else {
            throw RemoteError.missingCredential
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: action.route == "/dots-send" ? 60 : 15)
        request.httpMethod = action.method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.persistentDeviceID(), forHTTPHeaderField: "X-Neo-Mobile-Device")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let data = action.data {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NeoMobileOAuthNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, rawResponse) = try await session.data(for: request)
        try Task.checkCancellation()
        guard endpoint == selected, credentialGeneration == generation, oauthGrant?.origin == grant.origin else {
            throw RemoteError.missingCredential
        }
        guard let response = rawResponse as? HTTPURLResponse else { throw RemoteError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw RemoteError.http(response.statusCode) }
        if response.statusCode == 204 && data.isEmpty { return "{}" }
        guard data.count <= 65_536,
              response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("application/json") == true,
              let json = String(data: data, encoding: .utf8),
              (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) != nil else {
            throw RemoteError.invalidResponse
        }
        return json
    }

    // SwiftUI fallback uses the same transport and registered server action as JS.
    func requestPersonalSignInCode() async throws -> PersonalSignInCode {
        guard canRequestPersonalSignInCode else { throw RemoteError.missingCredential }
        let started = Date()
        let reply = try await authenticatedMobileREST(.init(method: "POST", route: "/get-code", body: "{}"))
        guard let value = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
              let code = value["code"] as? String, code.utf8.count == 6,
              code.utf8.allSatisfy({ (48...57).contains($0) }),
              let seconds = value["expiresIn"] as? Int, (1...120).contains(seconds),
              started.addingTimeInterval(Double(seconds)) > Date() else { throw RemoteError.invalidResponse }
        return PersonalSignInCode(digits: code, expiresAt: started.addingTimeInterval(Double(seconds)))
    }

    func acquireEscalations(ackIDs: [String] = []) async throws -> [String: Any] {
        try await mobileDeviceREST(path: "/mobile/escalations/acquire",
            body: ["deviceId": Self.persistentDeviceID(), "ackIds": ackIDs])
    }

    // These two app-internal tools retain direct MCP names at the Neo gateway.
    // Do not depend on model-visible discovery for app-only capabilities.
    private static let directAppOnlyToolNames: Set<String> = ["review.preview.acquire", "markcut.preview.media"]

    static func resolvedToolName(_ requested: String, advertised: [String]) -> String? {
        if directAppOnlyToolNames.contains(requested) { return requested }
        return advertised.first { $0 == requested || $0.hasSuffix("." + requested) }
    }

    private func callAuthenticatedTool(_ toolName: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        // Resolve the requested provider tool on the saved HTTPS endpoint; never
        // redirect credentials to an endpoint carried by a review request.
        guard URL(string: endpoint)?.scheme == "https", !bearer.isEmpty else { throw RemoteError.missingCredential }
        // App-only MCP tools are deliberately absent from generic tools/list.
        // The app knows their exact, Neo-owned names; routing through discovery
        // makes review acquisition and media playback fail with toolsUnavailable.
        if !Self.directAppOnlyToolNames.contains(toolName) && remoteToolNames.isEmpty {
            let listing = try await requestRPC(method: "tools/list", params: [:], address: endpoint)
            remoteToolNames = (listing["tools"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
        }
        guard let name = Self.resolvedToolName(toolName, advertised: remoteToolNames) else {
            throw RemoteError.toolsUnavailable
        }
        let response = try await requestRPC(method: "tools/call", params: ["name":name,"arguments":arguments], address:endpoint)
        let blocks = response["content"] as? [[String: Any]] ?? []
        if response["isError"] as? Bool == true {
            throw RemoteError.toolFailure(blocks.compactMap { $0["text"] as? String }.joined(separator:"\n"))
        }
        if let structured = response["structuredContent"] as? [String: Any] { return structured }
        if let text = blocks.compactMap({ $0["text"] as? String }).first,
           let data = text.data(using:.utf8),
           let dictionary = try? JSONSerialization.jsonObject(with:data) as? [String:Any] { return dictionary }
        return response
    }

    private func rpc(method: String, params: [String: Any]) async throws -> [String: Any] {
        let selection = endpoint, revision = credentialGeneration
        func verifySelection() throws {
            guard !Task.isCancelled, endpoint == selection, credentialGeneration == revision else {
                throw CancellationError()
            }
        }
        if oauthGrant != nil {
            // Renewable OAuth credentials are never sent to a Bonjour LAN
            // hint or plaintext HTTP, even when legacy LAN mode is enabled.
            let selected=endpoint
            let response=try await requestRPC(method:method,params:params,address:selected)
            try verifySelection()
            activeEndpoint=selected
            return response
        }
        if let activeEndpoint {
            do {
                let response = try await requestRPC(method: method, params: params, address: activeEndpoint)
                try verifySelection()
                return response
            } catch {
                try verifySelection()
                guard activeEndpoint != endpoint else { throw error }
                self.activeEndpoint = endpoint
                let response = try await requestRPC(method: method, params: params, address: endpoint)
                try verifySelection()
                return response
            }
        }
        if let localEndpoint {
            do {
                let response = try await requestRPC(method: method, params: params, address: localEndpoint)
                try verifySelection()
                activeEndpoint = localEndpoint
                return response
            } catch {
                try verifySelection()
                // LAN unavailable or rejects this credential: use the existing gateway.
            }
        }
        let response = try await requestRPC(method: method, params: params, address: endpoint)
        try verifySelection()
        activeEndpoint = endpoint
        return response
    }

    private func requestRPC(method: String, params: [String: Any], address: String) async throws -> [String: Any] {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme ?? ""),
              !bearer.isEmpty else {
            throw RemoteError.invalidEndpoint
        }
        requestID += 1
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let selected=endpoint
        let token=try await currentBearer()
        guard endpoint==selected,oauthGrant==nil || address==selected && url.scheme=="https" else{throw RemoteError.missingCredential}
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = address == localEndpoint && activeEndpoint == nil ? 2 : 20
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": requestID, "method": method, "params": params
        ])
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false
        let session=URLSession(configuration:config,delegate:NeoMobileOAuthNoRedirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        let (data,response)=try await session.data(for:request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw RemoteError.http((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RemoteError.invalidResponse
        }
        if let fault = envelope["error"] as? [String: Any] {
            throw RemoteError.rpcFault(fault["code"] as? Int ?? 0, fault["message"] as? String ?? "Remote MCP error")
        }
        guard let result = envelope["result"] as? [String: Any] else {
            throw RemoteError.invalidResponse
        }
        return result
    }

    private static func oauthAccount(for endpoint:String)->String {
        credentialAccount(for:endpoint)+".oauth-v1"
    }
    private static func loadGrant(for endpoint:String)->NeoMobileOAuthGrant? {
        guard let raw=readSecret(account:oauthAccount(for:endpoint)),
            let grant=try? JSONDecoder().decode(NeoMobileOAuthGrant.self,from:Data(raw.utf8)),
            (try? NeoMobileOAuth.origin(for:endpoint))==grant.origin else{return nil}
        return grant
    }
    private func loadSavedCredential(for endpoint:String) {
        verifiedNode = nil
        credentialGeneration=UUID()
        // A refresh request already sent must be allowed to finish writing
        // its rotated credential. Its result is never used by a new selection.
        oauthGrant=Self.loadGrant(for:endpoint)
        bearer=oauthGrant?.accessToken ?? Self.readSecret(account:Self.credentialAccount(for:endpoint)) ?? ""
    }
    private func currentBearer(enroll:Bool=false) async throws -> String {
        let selected=endpoint,generation=credentialGeneration
        let revision=credentialRevisions[selected] ?? UUID()
        credentialRevisions[selected]=revision
        guard !bearer.isEmpty else{throw RemoteError.missingCredential}
        if let grant=oauthGrant,!grant.needsRefresh{return grant.accessToken}
        let old=oauthGrant
        let shouldEnroll=old==nil && enroll && !attemptedEnrollment.contains(selected)
            && (try? NeoMobileOAuth.origin(for:selected)) != nil
        guard old != nil || shouldEnroll || oauthFlight?.endpoint==selected else{return bearer}
        let id:UUID,task:Task<NeoMobileOAuthGrant,Error>
        if let flight=oauthFlight,flight.endpoint==selected,flight.revision==revision {
            id=flight.id;task=flight.task
        }else{
            if let flight=oauthFlight {
                // Serialize rotations across Master selection changes too.
                _=try? await flight.task.value
                guard endpoint==selected,credentialGeneration==generation else{throw RemoteError.missingCredential}
                if oauthFlight?.id==flight.id{oauthFlight=nil}
                oauthGrant=Self.loadGrant(for:selected)
                return try await currentBearer(enroll:enroll)
            }
            id=UUID()
            let legacy=bearer
            if shouldEnroll{attemptedEnrollment.insert(selected)}
            task=Task {
                let next:NeoMobileOAuthGrant
                if let old {next=try await NeoMobileOAuth.refresh(old)}
                else {next=try await NeoMobileOAuth.enroll(endpoint:selected,operatorCode:legacy,deviceID:Self.persistentDeviceID())}
                guard self.credentialRevisions[selected]==revision else{
                    try? await NeoMobileOAuth.revoke(next)
                    throw RemoteError.missingCredential
                }
                do{
                    let data=try JSONEncoder().encode(next)
                    try Self.saveSecret(String(decoding:data,as:UTF8.self),account:Self.oauthAccount(for:selected))
                    Self.deleteSecret(account:Self.credentialAccount(for:selected))
                }catch{try? await NeoMobileOAuth.revoke(next);throw error}
                return next
            }
            oauthFlight=(id,selected,revision,task)
        }
        defer{if oauthFlight?.id==id{oauthFlight=nil}}
        do{
            let next=try await task.value
            guard endpoint==selected,credentialGeneration==generation else{throw RemoteError.missingCredential}
            oauthGrant=next;bearer=next.accessToken;activeEndpoint=selected
            return next.accessToken
        }catch{
            guard endpoint==selected,credentialGeneration==generation else{throw RemoteError.missingCredential}
            // Older/manual short-lived credentials may not have operator
            // consent; keep their previous behavior. A renewable grant never
            // falls back to an old Master token after refresh failure.
            if old==nil,shouldEnroll{return bearer}
            throw error
        }
    }

    private static func credentialAccount(for url: String) -> String {
        let digest = SHA256.hash(data: Data(url.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return "com.neox.app.remote-mcp-token." + digest
    }

    private static func deleteSecret(account: String) {
        SecItemDelete([
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: account
        ] as CFDictionary)
    }

    private static func readSecret(account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrAccount as String: account,
                                     kSecReturnData as String: true,
                                     kSecMatchLimit as String: kSecMatchLimitOne]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func saveSecret(_ secret: String, account: String) throws {
        let query = [kSecClass as String: kSecClassGenericPassword,
                     kSecAttrAccount as String: account] as CFDictionary
        let update=SecItemUpdate(query,[kSecValueData as String:Data(secret.utf8)] as CFDictionary)
        if update==errSecSuccess{return}
        guard update==errSecItemNotFound else{throw RemoteError.credentialSave}
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(secret.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        guard SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess else {
            throw RemoteError.credentialSave
        }
    }
}

enum RemoteError: LocalizedError {
    case invalidEndpoint, missingCredential, invalidResponse, toolsUnavailable, credentialSave, nodeIdentityMismatch
    case http(Int), toolFailure(String), rpcFault(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "Enter your Mac's secure address."
        case .missingCredential: "Enter your Mac's access code."
        case .nodeIdentityMismatch: "Could not verify this Mac’s identity. Check its secure address and pairing."
        case .invalidResponse: "Your Mac sent an unexpected reply."
        case .toolsUnavailable: "Commands are not available on this Mac."
        case .credentialSave: "Could not save the access code."
        case .http(let status): "Could not connect to your Mac (\(status))."
        case .toolFailure(let reason), .rpcFault(_, let reason): reason
        }
    }
}
