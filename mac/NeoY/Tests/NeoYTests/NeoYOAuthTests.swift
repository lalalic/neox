import CryptoKit
import XCTest

@testable import NeoY

final class NeoYOAuthTests: XCTestCase {
    func testRegistrationCapacityReclaimsOnlyStaleUnusedClients() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-registry-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = dir.appendingPathComponent("oauth.json")
        let callback = "http://127.0.0.1:8765/neo/oauth/callback"
        let consent = "fixture-only"
        let now = Date().timeIntervalSince1970
        let old = now - 40 * 24 * 3600
        func service() -> NeoYOAuthService {
            NeoYOAuthService(clientID: "configured", consentToken: consent, stateURL: state)
        }
        func readState() throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [String: Any])
        }
        func id(_ n: Int) -> String { "neo-dcr-" + String(format: "%032x", n) }
        func client(_ n: Int, since: TimeInterval, activity: TimeInterval? = nil,
                    binding: String? = nil) -> [String: Any] {
            var value: [String: Any] = ["id": id(n), "clientName": "Fixture \(n)",
                                        "redirectUris": [callback], "createdAt": since]
            if let activity { value["lastRegistrationActivityAt"] = activity }
            if let binding { value["nodeBinding"] = binding }
            return value
        }
        func token(_ plain: String, client: Int, expiry: TimeInterval) -> [String: Any] {
            let digest = SHA256.hash(data: Data(plain.utf8)).map { String(format: "%02x", $0) }.joined()
            return ["digest": digest, "clientID": id(client), "expiresAt": expiry]
        }
        func register(_ service: NeoYOAuthService, name: String = "Fixture new portable client") throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: "/register", requestTarget: "/register",
                           headers: ["host": "127.0.0.1:9223"], body: try JSONSerialization.data(
                            withJSONObject: ["client_name": name, "redirect_uris": [callback]]))
        }
        func registered() throws -> Set<String> {
            let rows = try XCTUnwrap(try readState()["clients"] as? [[String: Any]])
            return Set(rows.compactMap { $0["id"] as? String })
        }
        _ = service()
        var snapshot = try readState()
        let fresh = (7...32).map { client($0, since: now) }
        snapshot["clients"] = [
            client(1, since: old), client(2, since: old), client(3, since: old),
            client(4, since: old, activity: now), client(5, since: old, binding: "fixture-node"),
            client(6, since: old)
        ] + fresh
        snapshot["access"] = [token("valid-fixture-access", client: 2, expiry: now + 3600)]
        snapshot["refresh"] = [
            token("valid-fixture-refresh", client: 3, expiry: now + 3600),
            token("expired-fixture-refresh", client: 6, expiry: now - 60)
        ]
        try JSONSerialization.data(withJSONObject: snapshot).write(to: state, options: .atomic)

        let restored = service()
        let afterCleanup = try registered()
        XCTAssertEqual(afterCleanup, Set((2...32).filter { $0 != 6 }.map(id)))
        XCTAssertTrue(restored.isAuthorizedBearer("valid-fixture-access"))
        XCTAssertEqual(try register(restored)?.status, 201)
        XCTAssertEqual(try registered().count, 31)
        XCTAssertEqual(try (readState()["refresh"] as? [[String: Any]])?.count, 1)
        XCTAssertTrue(service().isAuthorizedBearer("valid-fixture-access"))

        // Admission under pressure must not invalidate an authorization already in progress.
        snapshot["access"] = []
        snapshot["refresh"] = []
        snapshot["clients"] = [client(1, since: old), client(2, since: old)]
            + (3...31).map { client($0, since: now) }
        try JSONSerialization.data(withJSONObject: snapshot).write(to: state, options: .atomic)
        let pendingService = service()
        var query = URLComponents()
        query.path = "/authorize"
        query.queryItems = [
            URLQueryItem(name: "client_id", value: id(2)),
            URLQueryItem(name: "redirect_uri", value: callback),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: String(repeating: "a", count: 43))
        ]
        XCTAssertEqual(pendingService.handle(method: "GET", path: "/authorize",
            requestTarget: try XCTUnwrap(query.string), headers: ["host": "127.0.0.1:9223"], body: nil)?.status, 200)
        XCTAssertEqual(try register(pendingService)?.status, 201)
        XCTAssertEqual(try register(pendingService, name: "Fixture second client")?.status, 201)
        XCTAssertFalse(try registered().contains(id(1)))
        XCTAssertTrue(try registered().contains(id(2)))

        // When every slot is fresh, keep the capacity bound without evicting any client.
        snapshot["clients"] = (1...32).map { client($0, since: now) }
        try JSONSerialization.data(withJSONObject: snapshot).write(to: state, options: .atomic)
        XCTAssertEqual(try register(service())?.status, 429)
        XCTAssertEqual(try registered(), Set((1...32).map(id)))
    }

    func testExternalClientPairingIsDistinctAndRenewable() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("neo-external-pair-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let headers = ["host": "127.0.0.1:9223", "x-neo-direct-loopback": "true", "content-type": "application/json"]
        let service = NeoYOAuthService(clientID: "configured", consentToken: "synthetic-secret",
            stateURL: directory.appendingPathComponent("oauth.json"),
            mobilePairingApproval: { _, _, _, completion in completion(false) },
            externalPairingApproval: { _, _, code, completion in completion(code == "123456") })
        let callback = "http://127.0.0.1:8765/neo/oauth/callback"
        let verifier = String(repeating: "a", count: 43)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        func obj(_ response: NeoYOAuthHTTPResponse?) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(response?.body)) as? [String: Any])
        }
        func post(_ path: String, _ fields: [String: Any]) throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: path, requestTarget: path, headers: headers,
                           body: try JSONSerialization.data(withJSONObject: fields))
        }
        func form(_ path: String, _ fields: [String: String]) -> NeoYOAuthHTTPResponse? {
            var components = URLComponents()
            components.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
            return service.handle(method: "POST", path: path, requestTarget: path, headers: headers,
                                  body: Data((components.percentEncodedQuery ?? "").utf8))
        }
        func begin(_ device: String, prefix: String) throws -> (String, String) {
            let registration = try post("/register", ["client_name": prefix + device, "redirect_uris": [callback]])
            XCTAssertEqual(registration?.status, 201)
            let client = try XCTUnwrap(try obj(registration)["client_id"] as? String)
            var components = URLComponents()
            components.path = "/authorize"
            components.queryItems = [
                URLQueryItem(name: "client_id", value: client), URLQueryItem(name: "redirect_uri", value: callback),
                URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"), URLQueryItem(name: "state", value: "test-state")
            ]
            let response = service.handle(method: "GET", path: "/authorize", requestTarget: try XCTUnwrap(components.string),
                                          headers: headers, body: nil)
            let html = String(decoding: try XCTUnwrap(response?.body), as: UTF8.self)
            let start = try XCTUnwrap(html.range(of: "name=\"rid\" value=\""))
            let tail = html[start.upperBound...]
            let end = try XCTUnwrap(tail.firstIndex(of: "\""))
            return (client, String(tail[..<end]))
        }
        func status(_ route: String, _ ticket: String) -> NeoYOAuthHTTPResponse? {
            service.handle(method: "GET", path: route, requestTarget: route + "?id=" + ticket, headers: headers, body: nil)
        }
        let device = UUID().uuidString
        let (client, rid) = try begin(device, prefix: "Neo MCP client: ")
        let body = ["rid": rid, "device_id": device, "verification_code": "123456"]
        XCTAssertEqual(try post("/mobile/pair/request", body)?.status, 429)
        let requested = try post("/mcp/pair/request", body)
        XCTAssertEqual(requested?.status, 202)
        let ticket = try XCTUnwrap(try obj(requested)["id"] as? String)
        XCTAssertEqual(status("/mobile/pair/status", ticket)?.status, 404)
        try await Task.sleep(nanoseconds: 30_000_000)
        let approved = try obj(status("/mcp/pair/status", ticket))
        XCTAssertEqual(approved["status"] as? String, "approved")
        let voucher = try XCTUnwrap(approved["voucher"] as? String)
        let approval = form("/authorize", ["rid": rid, "token": voucher])
        XCTAssertEqual(approval?.status, 302)
        let location = try XCTUnwrap(approval?.headers["Location"])
        let code = try XCTUnwrap(URLComponents(string: location)?.queryItems?.first(where: {$0.name == "code"})?.value)
        let grant = try obj(form("/token", ["grant_type": "authorization_code", "client_id": client,
                     "redirect_uri": callback, "code": code, "code_verifier": verifier]))
        let access = try XCTUnwrap(grant["access_token"] as? String)
        let refresh = try XCTUnwrap(grant["refresh_token"] as? String)
        XCTAssertEqual(grant["expires_in"] as? Int, 3600)
        XCTAssertTrue(service.isAuthorizedBearer(access))
        XCTAssertFalse(service.isRegisteredMobileBearer(access, deviceID: device))
        XCTAssertFalse(service.isEnrolledMobileBearer(access))
        let next = try obj(form("/token", ["grant_type": "refresh_token", "client_id": client, "refresh_token": refresh]))
        let rotated = try XCTUnwrap(next["refresh_token"] as? String)
        XCTAssertNotEqual(rotated, refresh)
        XCTAssertEqual(form("/token", ["grant_type": "refresh_token", "client_id": client, "refresh_token": refresh])?.status, 400)
        XCTAssertEqual(form("/revoke", ["token": rotated, "revoke_grant": "true"])?.status, 200)
        XCTAssertFalse(service.isAuthorizedBearer(try XCTUnwrap(next["access_token"] as? String)))
        let mobile = UUID().uuidString
        let (_, mobileRID) = try begin(mobile, prefix: "Neo Mobile registered device: ")
        XCTAssertEqual(try post("/mcp/pair/request", ["rid": mobileRID, "device_id": mobile, "verification_code": "123456"])?.status, 429)
        let denied = UUID().uuidString
        let (_, deniedRID) = try begin(denied, prefix: "Neo MCP client: ")
        let deniedRequest = try post("/mcp/pair/request", ["rid": deniedRID, "device_id": denied, "verification_code": "654321"])
        let deniedTicket = try XCTUnwrap(try obj(deniedRequest)["id"] as? String)
        try await Task.sleep(nanoseconds: 30_000_000)
        let denial = try obj(status("/mcp/pair/status", deniedTicket))
        XCTAssertEqual(denial["status"] as? String, "denied")
        XCTAssertNil(denial["voucher"])
    }

    func testMobilePairingRequiresExactPendingDeviceAndIssuesSingleUseOAuthVoucher() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-mobile-pair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let headers = ["host": "127.0.0.1:9223", "x-neo-direct-loopback": "true", "content-type": "application/json"]
        let secret = "synthetic-master-secret-for-pairing-tests"
        let service = NeoYOAuthService(clientID: "configured", consentToken: secret,
            stateURL: directory.appendingPathComponent("oauth.json"),
            mobilePairingApproval: { _, _, _, completion in completion(true) })
        let callback = "http://127.0.0.1:8765/neo/oauth/callback"
        let verifier = String(repeating: "b", count: 43)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        func exchange(_ response: NeoYOAuthHTTPResponse, client: String) throws -> [String: Any] {
            let url = try XCTUnwrap(URLComponents(string: try XCTUnwrap(response.headers["Location"])))
            let code = try XCTUnwrap(url.queryItems?.first(where: { $0.name == "code" })?.value)
            let data = Data("grant_type=authorization_code&client_id=\(client)&code=\(code)&code_verifier=\(verifier)".utf8)
            let tokens = try XCTUnwrap(service.handle(method: "POST", path: "/token", requestTarget: "/token", headers: headers, body: data))
            XCTAssertEqual(tokens.status, 200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(tokens.body)) as? [String: Any])
        }

        func postJSON(_ path: String, _ value: [String: Any]) throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: path, requestTarget: path, headers: headers,
                body: try JSONSerialization.data(withJSONObject: value))
        }
        func register(_ name: String) throws -> String {
            let response = try XCTUnwrap(postJSON("/register", ["client_name": name,
                "redirect_uris": [callback], "token_endpoint_auth_method": "none"]))
            XCTAssertEqual(response.status, 201)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(response.body)) as? [String: Any])
            return try XCTUnwrap(object["client_id"] as? String)
        }
        func beginAuthorization(_ clientID: String) throws -> String {
            var query = URLComponents()
            query.path = "/authorize"
            query.queryItems = [
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: callback),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
            ]
            let response = service.handle(method: "GET", path: "/authorize",
                requestTarget: try XCTUnwrap(query.string), headers: headers, body: nil)
            let page = String(decoding: try XCTUnwrap(response?.body), as: UTF8.self)
            let start = try XCTUnwrap(page.range(of: "name=\"rid\" value=\""))
            let end = try XCTUnwrap(page[start.upperBound...].firstIndex(of: "\""))
            return String(page[start.upperBound..<end])
        }
        func status(_ id: String) throws -> [String: Any] {
            let response = service.handle(method: "GET", path: "/mobile/pair/status",
                requestTarget: "/mobile/pair/status?id=\(id)", headers: headers, body: nil)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(response?.body)) as? [String: Any])
        }

        let deviceID = UUID().uuidString
        let clientID = try register("Neo Mobile registered device: \(deviceID)")
        let rid = try beginAuthorization(clientID)
        let insecureHeaders = headers.merging(["x-neo-direct-loopback": "false"]) { _, new in new }
        XCTAssertEqual(service.handle(method: "POST", path: "/mobile/pair/request", requestTarget: "/mobile/pair/request",
            headers: insecureHeaders, body: try JSONSerialization.data(withJSONObject: ["rid": rid, "device_id": deviceID,
                "verification_code": "123456"]))?.status, 403,
            "A remote cleartext peer cannot pass a forged loopback Host header.")
        XCTAssertEqual(service.handle(method: "POST", path: "/mobile/pair/request", requestTarget: "/mobile/pair/request",
            headers: headers, body: Data(repeating: 32, count: 1025))?.status, 400,
            "Oversized request bodies must be rejected.")
        XCTAssertEqual(try postJSON("/mobile/pair/request", ["rid": "unknown-rid", "device_id": deviceID,
            "verification_code": "123456"])?.status, 429, "Unknown authorization requests must fail closed.")
        XCTAssertEqual(try postJSON("/mobile/pair/request", ["rid": rid, "device_id": UUID().uuidString,
            "verification_code": "123456"])?.status, 429, "A different device cannot claim this OAuth request.")
        let requested = try XCTUnwrap(postJSON("/mobile/pair/request", ["rid": rid, "device_id": deviceID,
            "verification_code": "123456"]))
        XCTAssertEqual(requested.status, 202)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(requested.body)) as? [String: Any])
        let id = try XCTUnwrap(request["id"] as? String)
        XCTAssertEqual(id.count, 43)
        XCTAssertEqual(try postJSON("/mobile/pair/request", ["rid": rid, "device_id": deviceID,
            "verification_code": "123456"])?.status, 429, "Repeated pairing requests are throttled.")
        try await Task.sleep(nanoseconds: 20_000_000)
        let approved = try status(id)
        XCTAssertEqual(approved["status"] as? String, "approved")
        let voucher = try XCTUnwrap(approved["voucher"] as? String)
        XCTAssertEqual(voucher.count, 43)

        let otherProvider = try register("Claude")
        let otherRID = try beginAuthorization(otherProvider)
        let foreignVoucher = service.handle(method: "POST", path: "/authorize", requestTarget: "/authorize",
            headers: headers, body: Data("rid=\(otherRID)&token=\(voucher)".utf8))
        XCTAssertEqual(foreignVoucher?.status, 403, "Mobile voucher must be bound to its exact OAuth client and RID.")
        let allowed = service.handle(method: "POST", path: "/authorize", requestTarget: "/authorize",
            headers: headers, body: Data("rid=\(rid)&token=\(voucher)".utf8))
        XCTAssertEqual(allowed?.status, 302)
        let issued = try exchange(XCTUnwrap(allowed), client: clientID)
        let device = try XCTUnwrap(UUID(uuidString: deviceID))
        let access = try XCTUnwrap(issued["access_token"] as? String)
        XCTAssertTrue(service.permitsPersonalCode(access, deviceID: device))
        XCTAssertFalse(service.permitsPersonalCode(access, deviceID: UUID()))
        XCTAssertFalse(service.permitsPersonalCode(secret, deviceID: device))
        let refresh = try XCTUnwrap(issued["refresh_token"] as? String)
        let rotated = try XCTUnwrap(service.handle(method: "POST", path: "/token", requestTarget: "/token",
            headers: headers, body: Data("grant_type=refresh_token&client_id=\(clientID)&refresh_token=\(refresh)".utf8)))
        let refreshed = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(rotated.body)) as? [String: Any])
        let updated = try XCTUnwrap(refreshed["access_token"] as? String)
        XCTAssertTrue(service.permitsPersonalCode(updated, deviceID: device))
        let reloaded = NeoYOAuthService(clientID: "configured", consentToken: secret,
                                         stateURL: directory.appendingPathComponent("oauth.json"))
        XCTAssertTrue(reloaded.permitsPersonalCode(updated, deviceID: device))
        let nextRefresh = try XCTUnwrap(refreshed["refresh_token"] as? String)
        _ = reloaded.handle(method: "POST", path: "/revoke", requestTarget: "/revoke", headers: headers,
                             body: Data("token=\(nextRefresh)&client_id=\(clientID)".utf8))
        XCTAssertFalse(reloaded.permitsPersonalCode(updated, deviceID: device))
        let legacyRID = try beginAuthorization(clientID)
        let legacyApproval = try XCTUnwrap(service.handle(method: "POST", path: "/authorize", requestTarget: "/authorize",
            headers: headers, body: Data("rid=\(legacyRID)&token=\(secret)".utf8)))
        let legacyTokens = try exchange(legacyApproval, client: clientID)
        XCTAssertFalse(service.permitsPersonalCode(legacyTokens["access_token"] as? String, deviceID: device),
                       "A client name and ordinary operator OAuth grant do not prove device pairing.")
        let legacyAccess = try XCTUnwrap(legacyTokens["access_token"] as? String)
        let legacyRefresh = try XCTUnwrap(legacyTokens["refresh_token"] as? String)
        XCTAssertEqual(service.requestPersonalCodeApproval(secret, deviceID: device).status, 403)
        XCTAssertEqual(service.requestPersonalCodeApproval(legacyAccess, deviceID: UUID()).status, 403)
        let upgrade = service.requestPersonalCodeApproval(legacyAccess, deviceID: device)
        XCTAssertEqual(upgrade.status, 202)
        XCTAssertFalse(service.permitsPersonalCode(legacyAccess, deviceID: device, signInOnly: true),
                       "The requested upgrade is not authorization before Mac consent")
        let upgradeBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(upgrade.body)) as? [String:String])
        XCTAssertEqual(upgradeBody["verificationCode"]?.count, 6)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(service.permitsPersonalCode(legacyAccess, deviceID: device, signInOnly: true))
        XCTAssertFalse(service.permitsPersonalCode(legacyAccess, deviceID: device),
                       "Code-only approval must not grant native Dots gateway access")
        let legacyRotation = try XCTUnwrap(service.handle(method:"POST", path:"/token", requestTarget:"/token",
            headers:headers, body:Data("grant_type=refresh_token&client_id=\(clientID)&refresh_token=\(legacyRefresh)".utf8)))
        let legacyRotated = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(legacyRotation.body)) as? [String:Any])
        let legacyUpdated = try XCTUnwrap(legacyRotated["access_token"] as? String)
        XCTAssertTrue(service.permitsPersonalCode(legacyUpdated, deviceID: device, signInOnly: true))
        XCTAssertFalse(service.permitsPersonalCode(legacyUpdated, deviceID: UUID(), signInOnly: true))


        let replay = service.handle(method: "POST", path: "/authorize", requestTarget: "/authorize",
            headers: headers, body: Data("rid=\(rid)&token=\(voucher)".utf8))
        XCTAssertEqual(replay?.status, 400, "Consumed OAuth request and voucher cannot be replayed.")

        let unaffectedRID = try beginAuthorization(otherProvider)
        let masterApproval = service.handle(method: "POST", path: "/authorize", requestTarget: "/authorize",
            headers: headers, body: Data("rid=\(unaffectedRID)&token=\(secret)".utf8))
        XCTAssertEqual(masterApproval?.status, 302, "Existing /authorize master-token approval remains available.")
    }

    func testMobilePairingExpiryAndDenialNeverReturnVoucher() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-mobile-pair-expiry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let headers = ["host": "127.0.0.1:9223", "x-neo-direct-loopback": "true", "content-type": "application/json"]
        let callback = "http://127.0.0.1:8765/neo/oauth/callback"
        let service = NeoYOAuthService(clientID: "configured", consentToken: "synthetic-master-secret",
            stateURL: directory.appendingPathComponent("oauth.json"), mobilePairingTTL: 0.01,
            mobilePairingApproval: { _, _, _, _ in })
        let deviceID = UUID().uuidString
        let registration = service.handle(method: "POST", path: "/register", requestTarget: "/register",
            headers: headers, body: try JSONSerialization.data(withJSONObject: ["client_name": "Neo Mobile registered device: \(deviceID)",
                "redirect_uris": [callback], "token_endpoint_auth_method": "none"]))
        let registrationObject = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(registration?.body)) as? [String: Any])
        let clientID = try XCTUnwrap(registrationObject["client_id"] as? String)
        var query = URLComponents()
        query.path = "/authorize"
        query.queryItems = [URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "redirect_uri", value: callback),
            URLQueryItem(name: "code_challenge", value: String(repeating: "a", count: 43)),
            URLQueryItem(name: "code_challenge_method", value: "S256")]
        let page = service.handle(method: "GET", path: "/authorize", requestTarget: try XCTUnwrap(query.string), headers: headers, body: nil)
        let html = String(decoding: try XCTUnwrap(page?.body), as: UTF8.self)
        let start = try XCTUnwrap(html.range(of: "name=\"rid\" value=\""))
        let end = try XCTUnwrap(html[start.upperBound...].firstIndex(of: "\""))
        let rid = String(html[start.upperBound..<end])
        let request = service.handle(method: "POST", path: "/mobile/pair/request", requestTarget: "/mobile/pair/request",
            headers: headers, body: try JSONSerialization.data(withJSONObject: ["rid": rid, "device_id": deviceID,
                "verification_code": "654321"]))
        let requestObject = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request?.body)) as? [String: Any])
        let id = try XCTUnwrap(requestObject["id"] as? String)
        try await Task.sleep(nanoseconds: 30_000_000)
        let expired = service.handle(method: "GET", path: "/mobile/pair/status", requestTarget: "/mobile/pair/status?id=\(id)",
            headers: headers, body: nil)
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(expired?.body)) as? [String: Any])
        XCTAssertEqual(state["status"] as? String, "denied", "Pair status payload: \(state)")
        XCTAssertNil(state["voucher"])
    }

    func testMobilePairingDenialIsTerminalAndCredentialFree() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-mobile-pair-denied-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let headers = ["host": "127.0.0.1:9223", "x-neo-direct-loopback": "true", "content-type": "application/json"]
        let callback = "http://127.0.0.1:8765/neo/oauth/callback"
        let service = NeoYOAuthService(clientID: "configured", consentToken: "synthetic-master-secret",
            stateURL: directory.appendingPathComponent("oauth.json"),
            mobilePairingApproval: { _, _, _, completion in completion(false) })
        let deviceID = UUID().uuidString
        let registration = service.handle(method: "POST", path: "/register", requestTarget: "/register",
            headers: headers, body: try JSONSerialization.data(withJSONObject: ["client_name": "Neo Mobile registered device: \(deviceID)",
                "redirect_uris": [callback], "token_endpoint_auth_method": "none"]))
        let registrationObject = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(registration?.body)) as? [String: Any])
        let clientID = try XCTUnwrap(registrationObject["client_id"] as? String)
        var query = URLComponents()
        query.path = "/authorize"
        query.queryItems = [URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "redirect_uri", value: callback),
            URLQueryItem(name: "code_challenge", value: String(repeating: "a", count: 43)),
            URLQueryItem(name: "code_challenge_method", value: "S256")]
        let page = service.handle(method: "GET", path: "/authorize", requestTarget: try XCTUnwrap(query.string), headers: headers, body: nil)
        let html = String(decoding: try XCTUnwrap(page?.body), as: UTF8.self)
        let start = try XCTUnwrap(html.range(of: "name=\"rid\" value=\""))
        let end = try XCTUnwrap(html[start.upperBound...].firstIndex(of: "\""))
        let rid = String(html[start.upperBound..<end])
        let request = service.handle(method: "POST", path: "/mobile/pair/request", requestTarget: "/mobile/pair/request",
            headers: headers, body: try JSONSerialization.data(withJSONObject: ["rid": rid, "device_id": deviceID,
                "verification_code": "654321"]))
        let requestObject = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request?.body)) as? [String: Any])
        let id = try XCTUnwrap(requestObject["id"] as? String)
        try await Task.sleep(nanoseconds: 20_000_000)
        let response = service.handle(method: "GET", path: "/mobile/pair/status", requestTarget: "/mobile/pair/status?id=\(id)",
            headers: headers, body: nil)
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(response?.body)) as? [String: Any])
        XCTAssertEqual(state["status"] as? String, "denied", "Pair status payload: \(state)")
        XCTAssertNil(state["voucher"])
    }

    func testMobilePairingCapsOutstandingOperatorPromptsAtThree() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-mobile-pair-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let headers = ["host": "127.0.0.1:9223", "x-neo-direct-loopback": "true", "content-type": "application/json"]
        let callback = "http://127.0.0.1:8765/neo/oauth/callback"
        let service = NeoYOAuthService(clientID: "configured", consentToken: "synthetic-master-secret",
            stateURL: directory.appendingPathComponent("oauth.json"),
            mobilePairingApproval: { _, _, _, _ in })
        for index in 0..<4 {
            let deviceID = UUID().uuidString
            let registration = service.handle(method: "POST", path: "/register", requestTarget: "/register",
                headers: headers, body: try JSONSerialization.data(withJSONObject: ["client_name": "Neo Mobile registered device: \(deviceID)",
                    "redirect_uris": [callback], "token_endpoint_auth_method": "none"]))
            let registrationObject = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(registration?.body)) as? [String: Any])
            let clientID = try XCTUnwrap(registrationObject["client_id"] as? String)
            var query = URLComponents()
            query.path = "/authorize"
            query.queryItems = [URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "redirect_uri", value: callback),
                URLQueryItem(name: "code_challenge", value: String(repeating: "a", count: 43)),
                URLQueryItem(name: "code_challenge_method", value: "S256")]
            let page = service.handle(method: "GET", path: "/authorize", requestTarget: try XCTUnwrap(query.string), headers: headers, body: nil)
            let html = String(decoding: try XCTUnwrap(page?.body), as: UTF8.self)
            let start = try XCTUnwrap(html.range(of: "name=\"rid\" value=\""))
            let end = try XCTUnwrap(html[start.upperBound...].firstIndex(of: "\""))
            let rid = String(html[start.upperBound..<end])
            let request = service.handle(method: "POST", path: "/mobile/pair/request", requestTarget: "/mobile/pair/request",
                headers: headers, body: try JSONSerialization.data(withJSONObject: ["rid": rid, "device_id": deviceID,
                    "verification_code": "10000\(index)"]))
            XCTAssertEqual(request?.status, index < 3 ? 202 : 429)
        }
    }

    func testOneTimeSetupSecretIsProviderBoundAndNotAnMCPBearer() throws {
        let directory=FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-short-consent-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at: directory,withIntermediateDirectories:true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service=NeoYOAuthService(
            clientID:"test",
            consentToken:"synthetic-core-consent-test-0123456789abcdef",
            stateURL:directory.appendingPathComponent("native-oauth-state.json"))
        let geminiCallback="https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-d34d03a6c281870b96979948"
        XCTAssertNotNil(service.issueSetupAuthorization(provider:"gemini",redirectURI:geminiCallback))
        XCTAssertNil(service.issueSetupAuthorization(provider:"gemini"))
        XCTAssertNil(service.issueSetupAuthorization(provider:"gemini",redirectURI:"https://evil.example/steal"))
        XCTAssertNil(service.issueSetupAuthorization(provider:"gemini",redirectURI:geminiCallback+"?state=leak"))
        XCTAssertNil(service.issueSetupAuthorization(provider:"grok",redirectURI:geminiCallback))
        XCTAssertNil(service.issueSetupAuthorization(provider:"unapproved"),
                     "Only explicitly supported providers can receive short-lived setup inputs.")
        let chatgpt=try XCTUnwrap(service.issueSetupAuthorization(provider:"chatgpt"))
        XCTAssertFalse(service.isAuthorizedBearer(chatgpt.secret))
        let issued=try XCTUnwrap(service.issueSetupAuthorization(provider:"claude"))
        XCTAssertFalse(service.isAuthorizedBearer(issued.secret),
                       "Short-lived setup token must never grant MCP tool access.")
        XCTAssertTrue(issued.expiresAt.timeIntervalSinceNow <= 120.5)
        let headers=["host":"neoy.example","x-forwarded-proto":"https"]
        let redirect="https://claude.ai/api/mcp/auth_callback"
        let registered=service.handle(method:"POST",path:"/register",requestTarget:"/register",
            headers:headers,body:try JSONSerialization.data(withJSONObject:[
                "client_name":"Claude","redirect_uris":[redirect],
                "token_endpoint_auth_method":"none"]))
        XCTAssertEqual(registered?.status,201)
        let reg=try XCTUnwrap(JSONSerialization.jsonObject(with:XCTUnwrap(registered?.body)) as? [String:Any])
        let id=try XCTUnwrap(reg["client_id"] as? String)
        let target="/authorize?response_type=code&client_id=\(id)"
            + "&redirect_uri=https%3A%2F%2Fclaude.ai%2Fapi%2Fmcp%2Fauth_callback"
            + "&code_challenge=\(String(repeating:"a",count:43))&code_challenge_method=S256"
        func freshRequestID()->String {
            let response=service.handle(method:"GET",path:"/authorize",requestTarget:target,
                                        headers:headers,body:nil)
            let html=String(data:response?.body ?? Data(),encoding:.utf8) ?? ""
            let prefix="name=\"rid\" value=\""
            guard let range=html.range(of:prefix) else{return ""}
            return String(html[range.upperBound...].prefix(while:{$0 != "\"" }))
        }
        func approve(_ rid:String)->NeoYOAuthHTTPResponse? {
            let safe=issued.secret.addingPercentEncoding(withAllowedCharacters:.urlQueryAllowed) ?? ""
            return service.handle(method:"POST",path:"/authorize",requestTarget:"/authorize",
                headers:headers,body:Data("rid=\(rid)&token=\(safe)".utf8))
        }
        let first=freshRequestID()
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(approve(first)?.status,302)
        XCTAssertEqual(approve(freshRequestID())?.status,403,
                       "The same short-lived input cannot authorize a second OAuth request.")
        XCTAssertFalse(service.isAuthorizedBearer(issued.secret))
    }

    func testDiscoveryMethodNotAllowedAdvertisesSupportedMethods() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-405-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = NeoYOAuthService(
            clientID: "configured-client",
            consentToken: "test-static-token-0123456789abcdef",
            stateURL: directory.appendingPathComponent("native-oauth-state.json")
        )
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        let path = "/.well-known/oauth-authorization-server"
        let rejected = service.handle(method: "POST", path: path, requestTarget: path,
                                      headers: headers, body: nil)
        XCTAssertEqual(rejected?.status, 405)
        XCTAssertEqual(rejected?.headers["Allow"], "GET, HEAD, OPTIONS")
        let accepted = service.handle(method: "GET", path: path, requestTarget: path,
                                      headers: headers, body: nil)
        XCTAssertEqual(accepted?.status, 200)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(accepted?.body)) as? [String: Any])
        XCTAssertEqual(metadata["token_endpoint_auth_methods_supported"] as? [String], ["none"],
                       "Discovery must advertise only client authentication methods supported by registration")
    }

    func testNativeOAuthUsesIndependentStateFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let gatewayState = directory.appendingPathComponent("oauth-state.json")
        let gatewaySentinel = Data(#"{"v":2,"refresh":[{"d":"sentinel"}]}"#.utf8)
        try gatewaySentinel.write(to: gatewayState)

        let nativeState = directory.appendingPathComponent("native-oauth-state.json")
        _ = NeoYOAuthService(
            clientID: "neo-test-client",
            consentToken: "test-static-token-0123456789abcdef",
            stateURL: nativeState
        )

        XCTAssertEqual(try Data(contentsOf: gatewayState), gatewaySentinel)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nativeState.path))
    }

    func testRetiredPublicOAuthAudienceIsPrunedWithoutRevokingCanonicalTokens() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-retired-issuer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("native-oauth-state.json")
        let clientID = "neo-canonical-test-client"
        let consent = "synthetic-token-for-retired-host-regression"
        _ = NeoYOAuthService(clientID: clientID, consentToken: consent, stateURL: stateURL)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
        var stored = original
        let future = Date().timeIntervalSince1970 + 3600
        func accessEntry(_ token: String, audience: String) -> [String: Any] {
            let digest = SHA256.hash(data: Data(token.utf8))
                .map { String(format: "%02x", $0) }.joined()
            return ["digest": digest, "clientID": clientID, "audience": audience, "expiresAt": future]
        }
        stored["access"] = [
            accessEntry("legacy-token", audience: "https://neoy.qili2.com/mcp"),
            accessEntry("canonical-token", audience: "https://my.neo.qili2.com/mcp")]
        stored["refresh"] = [
            accessEntry("legacy-refresh", audience: "https://neoy.qili2.com/mcp"),
            accessEntry("canonical-refresh", audience: "https://my.neo.qili2.com/mcp")]
        try JSONSerialization.data(withJSONObject: stored).write(to: stateURL, options: .atomic)
        let restored = NeoYOAuthService(clientID: clientID, consentToken: consent, stateURL: stateURL)
        XCTAssertFalse(restored.isAuthorizedBearer("legacy-token"))
        XCTAssertTrue(restored.isAuthorizedBearer("canonical-token"))
        let cleaned = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertFalse(cleaned.contains(NeoYRetiredPublicHostname.legacy))
        let cleanedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
        let keptAccess = try XCTUnwrap(cleanedJSON["access"] as? [[String: Any]])
        XCTAssertEqual(keptAccess.count, 1)
        XCTAssertEqual(keptAccess.first?["audience"] as? String, "https://my.neo.qili2.com/mcp")
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
            .keys.sorted(), original.keys.sorted())
    }

    func testNativeOAuthImportsConfiguredGatewaySessionOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let clientID = "neo-configured-client"
        let consentToken = "test-static-token-0123456789abcdef"
        let accessToken = "existing-access-token"
        let refreshToken = "existing-refresh-token"
        let expires = (Date().timeIntervalSince1970 + 3600) * 1000
        let first = SHA256.hash(data: Data(consentToken.utf8))
        let epoch = SHA256.hash(data: Data(first)).map { String(format: "%02x", $0) }.joined()
        func digest(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let gateway: [String: Any] = [
            "v": 2,
            "bearerEpoch": epoch,
            "access": [["d": digest(accessToken), "exp": expires, "cid": clientID,
                        "aud": "https://neoy.example", "scope": "mcp"]],
            "refresh": [["d": digest(refreshToken), "exp": expires, "cid": clientID,
                         "aud": "https://neoy.example", "scope": "mcp"]],
        ]
        let gatewayState = directory.appendingPathComponent("oauth-state.json")
        try JSONSerialization.data(withJSONObject: gateway).write(to: gatewayState)
        let originalGatewayData = try Data(contentsOf: gatewayState)

        let service = NeoYOAuthService(
            clientID: clientID, consentToken: consentToken,
            stateURL: directory.appendingPathComponent("native-oauth-state.json"),
            gatewayStateURL: gatewayState
        )
        XCTAssertTrue(service.isAuthorizedBearer(accessToken))
        let response = service.handle(
            method: "POST", path: "/token", requestTarget: "/token",
            headers: ["host": "neoy.example", "content-type": "application/x-www-form-urlencoded"],
            body: Data("grant_type=refresh_token&client_id=\(clientID)&refresh_token=\(refreshToken)".utf8)
        )
        XCTAssertEqual(response?.status, 200)
        XCTAssertEqual(try Data(contentsOf: gatewayState), originalGatewayData)
    }

    func testNativeOAuthImportsDynamicGatewayClientAndSupportsRegistration() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-dynamic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let configuredID = "neo-configured-client"
        let dynamicID = "neo-dcr-0123456789abcdef0123456789abcdef"
        let consentToken = "test-static-token-0123456789abcdef"
        let accessToken = "dynamic-access-token"
        let refreshToken = "dynamic-refresh-token"
        let expires = (Date().timeIntervalSince1970 + 3600) * 1000
        let first = SHA256.hash(data: Data(consentToken.utf8))
        let epoch = SHA256.hash(data: Data(first)).map { String(format: "%02x", $0) }.joined()
        func digest(_ value: String) -> String {
            SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let gateway: [String: Any] = [
            "v": 2,
            "bearerEpoch": epoch,
            "clients": [[
                "id": dynamicID,
                "redirectUris": ["https://chatgpt.com/connector_platform_oauth_redirect"],
                "clientName": "ChatGPT",
                "createdAt": Date().timeIntervalSince1970 * 1000,
            ]],
            "access": [["d": digest(accessToken), "exp": expires, "cid": dynamicID,
                        "aud": "https://neoy.example", "scope": "mcp"]],
            "refresh": [["d": digest(refreshToken), "exp": expires, "cid": dynamicID,
                         "aud": "https://neoy.example", "scope": "mcp"]],
        ]
        let gatewayState = directory.appendingPathComponent("oauth-state.json")
        try JSONSerialization.data(withJSONObject: gateway).write(to: gatewayState)

        let service = NeoYOAuthService(
            clientID: configuredID, consentToken: consentToken,
            stateURL: directory.appendingPathComponent("native-oauth-state.json"),
            gatewayStateURL: gatewayState
        )
        XCTAssertTrue(service.isAuthorizedBearer(accessToken))
        let refreshed = service.handle(
            method: "POST", path: "/token", requestTarget: "/token",
            headers: ["host": "neoy.example", "content-type": "application/x-www-form-urlencoded"],
            body: Data("grant_type=refresh_token&client_id=\(dynamicID)&refresh_token=\(refreshToken)".utf8)
        )
        XCTAssertEqual(refreshed?.status, 200)
        let regularRenew = service.handle(
            method: "POST", path: "/token/renew", requestTarget: "/token/renew",
            headers: ["host": "neoy.example", "authorization": "Bearer \(accessToken)"], body: nil
        )
        XCTAssertEqual(regularRenew?.status, 401, "Standard OAuth access tokens must not self-renew")

        let registration = service.handle(
            method: "POST", path: "/register", requestTarget: "/register",
            headers: ["host": "neoy.example", "content-type": "application/json"],
            body: try JSONSerialization.data(withJSONObject: [
                "redirect_uris": ["https://chatgpt.com/connector_platform_oauth_redirect"],
                "client_name": "ChatGPT",
                "token_endpoint_auth_method": "none",
            ])
        )
        XCTAssertEqual(registration?.status, 201)
    }

    func testClaudeOAuthCallbackRegistrationRequiresExactTrustedURI() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-claude-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let service = NeoYOAuthService(
            clientID: "configured-client",
            consentToken: "test-static-token-0123456789abcdef",
            stateURL: directory.appendingPathComponent("native-oauth-state.json")
        )
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        func register(_ redirect: String) throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: "/register", requestTarget: "/register",
                headers: headers, body: try JSONSerialization.data(withJSONObject: [
                    "client_name": "Claude", "redirect_uris": [redirect],
                    "token_endpoint_auth_method": "none",
                ]))
        }

        let callback = "https://claude.ai/api/mcp/auth_callback"
        let registration = try register(callback)
        XCTAssertEqual(registration?.status, 201)
        let data = try XCTUnwrap(registration?.body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let clientID = try XCTUnwrap(object["client_id"] as? String)
        for untrusted in [
            "http://claude.ai/api/mcp/auth_callback",
            "https://claude.ai.evil.example/api/mcp/auth_callback",
            "https://claude.ai/api/mcp/auth_callback?next=evil",
            "https://claude.ai/api/mcp/other",
        ] {
            XCTAssertEqual(try register(untrusted)?.status, 400, untrusted)
        }

        let target = "/authorize?response_type=code&client_id=\(clientID)"
            + "&redirect_uri=https%3A%2F%2Fclaude.ai%2Fapi%2Fmcp%2Fauth_callback"
            + "&code_challenge=\(String(repeating: "a", count: 43))&code_challenge_method=S256"
        let authorization = service.handle(method: "GET", path: "/authorize", requestTarget: target,
            headers: headers, body: nil)
        XCTAssertEqual(authorization?.status, 200)
        XCTAssertTrue(authorization?.headers["Content-Security-Policy"]?.contains("https://claude.ai") == true)
        XCTAssertTrue(String(data: try XCTUnwrap(authorization?.body), encoding: .utf8)?
            .contains("requesting MCP client") == true)
    }

    func testGrokOAuthCallbackRegistrationAndAuthorization() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-grok-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }

        let service = NeoYOAuthService(
            clientID: "configured-client",
            consentToken: "test-static-token-0123456789abcdef",
            stateURL: directory.appendingPathComponent("native-oauth-state.json")
        )
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        func register(_ redirect: String) throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: "/register", requestTarget: "/register",
                headers: headers, body: try JSONSerialization.data(withJSONObject: [
                    "client_name": "Grok", "redirect_uris": [redirect],
                    "token_endpoint_auth_method": "none",
                ]))
        }

        let callback = "https://grok.com/connectors-oauth-exchange-code/"
        let registration = try register(callback)
        XCTAssertEqual(registration?.status, 201)
        let data = try XCTUnwrap(registration?.body)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let clientID = try XCTUnwrap(object["client_id"] as? String)
        for untrusted in [
            "http://grok.com/connectors-oauth-exchange-code/",
            "https://grok.com.evil.example/connectors-oauth-exchange-code/",
            "https://grok.com/connectors-oauth-exchange-code/?next=evil",
            "https://grok.com/connectors-oauth-exchange-code",
            "https://grok.com/other",
        ] {
            XCTAssertEqual(try register(untrusted)?.status, 400, untrusted)
        }

        let target = "/authorize?response_type=code&client_id=\(clientID)"
            + "&redirect_uri=https%3A%2F%2Fgrok.com%2Fconnectors-oauth-exchange-code%2F"
            + "&code_challenge=\(String(repeating: "a", count: 43))&code_challenge_method=S256"
        let authorization = service.handle(method: "GET", path: "/authorize", requestTarget: target,
            headers: headers, body: nil)
        XCTAssertEqual(authorization?.status, 200)
        XCTAssertTrue(authorization?.headers["Content-Security-Policy"]?.contains("https://grok.com") == true)
    }

    func testRejectedRedirectDiagnosticsDoNotDiscloseIdentifiersOrCredentials() {
        let shape = NeoYOAuthService.redirectDiagnosticShape(
            "https://sensitive-user:sensitive-pass@oauth-redirect.googleusercontent.com:443/r/user_bound_custom-mcp-1234abcd/?private-query#private-fragment")
        XCTAssertTrue(shape.contains("host=present pathBytes="))
        XCTAssertTrue(shape.contains("hhhhhhhh/"))
        XCTAssertTrue(shape.contains("port=true userinfo=true query=true fragment=true"))
        for secret in ["sensitive-user", "sensitive-pass", "1234abcd", "private-query", "private-fragment"] {
            XCTAssertFalse(shape.contains(secret))
        }
        XCTAssertFalse(NeoYOAuthService.redirectDiagnosticShape("https://private.example/secret").contains("private.example"))
    }

    func testGeminiDynamicCallbacksRemainExactlyBoundAndRequireConsentAndPKCE() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-gemini-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let secret = "test-only-gemini-consent"
        let stateURL = directory.appendingPathComponent("state.json")
        let service = NeoYOAuthService(clientID: "configured-client", consentToken: secret, stateURL: stateURL)
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        let base = "https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-"
        let callback = base + "12345678-abcd-4abc-8def-123456789abc"
        let other = base + "abcdef12-1234-4abc-8def-abcdef123456"
        func json(_ response: NeoYOAuthHTTPResponse?) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(response?.body)) as? [String: Any])
        }
        func post(_ service: NeoYOAuthService, _ path: String, _ fields: [String: Any]) throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: path, requestTarget: path, headers: headers,
                           body: try JSONSerialization.data(withJSONObject: fields))
        }
        func register(_ redirect: String) throws -> NeoYOAuthHTTPResponse? {
            try post(service, "/register", ["client_name": "Gemini", "redirect_uris": [redirect],
                                           "token_endpoint_auth_method": "none"])
        }
        let registration = try register(callback)
        XCTAssertEqual(registration?.status, 201)
        let client = try XCTUnwrap(json(registration)["client_id"] as? String)
        XCTAssertEqual(try json(registration)["redirect_uris"] as? [String], [callback])
        // Gemini DCR sends all six relays in one registration; test the
        // observed mixture of production UUID and nonproduction hex IDs.
        let six = ["oauth-redirect-sandbox", "oauth-redirect-test", "oauth-redirect"].flatMap { host in
            ["r", "a"].map { path in
                "https://\(host).googleusercontent.com/\(path)/user_bound_custom-mcp-"
                    + (host == "oauth-redirect" ? "12345678-abcd-4abc-8def-123456789abc" : "0123456789abcdef01234567")
            }
        }
        let all = try post(service, "/register", ["client_name": "Google", "redirect_uris": six,
                                                  "token_endpoint_auth_method": "none"])
        XCTAssertEqual(all?.status, 201)
        XCTAssertEqual(Set(try XCTUnwrap(json(all)["redirect_uris"] as? [String])), Set(six))
        let allID = try XCTUnwrap(json(all)["client_id"] as? String)
        XCTAssertNotEqual(allID, client)
        let mixed = try post(service, "/register", ["client_name": "Google", "redirect_uris": six + ["https://evil.example/callback"],
                                                    "token_endpoint_auth_method": "none"])
        XCTAssertEqual(mixed?.status, 400)
        let otherRegistration = try register(other)
        XCTAssertEqual(otherRegistration?.status, 201)
        XCTAssertNotEqual(try json(otherRegistration)["client_id"] as? String, client)
        XCTAssertFalse(try NeoYOAuthRedirectStore(directory: directory).list().contains(callback))
        XCTAssertEqual(try NeoYOAuthRedirectStore(directory: directory).rules().count, 8)
        for bad in [
            callback.replacingOccurrences(of: "https:", with: "http:"),
            callback.replacingOccurrences(of: ".com/", with: ".com.evil.example/"),
            callback.replacingOccurrences(of: ".com/", with: ".com:443/"),
            callback.replacingOccurrences(of: "https://", with: "https://user@"),
            callback.replacingOccurrences(of: "https://", with: "https://oauth-redirect.googleusercontent.com@"),
            callback.replacingOccurrences(of: "/r/", with: "/other/"),
            callback.replacingOccurrences(of: "12345678", with: "%312345678"),
            callback.replacingOccurrences(of: "abcd", with: "ABCD"),
            callback + "/", callback + "?next=evil", callback + "#fragment",
            callback + "\n", base, base + "not-a-uuid", base + "*",
            base + "0123456789abcdef0123456", base + "0123456789abcdef012345678",
            callback.replacingOccurrences(of: "oauth-redirect.", with: "oauth-redirect-dev."),
            callback.replacingOccurrences(of: "/r/", with: "/b/"),
            callback.replacingOccurrences(of: "googleusercontent.com", with: "google.com"),
        ] {
            XCTAssertEqual(try register(bad)?.status, 400, bad)
        }
        let verifier = String(repeating: "a", count: 43)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        func authorize(_ service: NeoYOAuthService, _ redirect: String, _ method: String = "S256",
                       clientID: String? = nil) throws -> NeoYOAuthHTTPResponse? {
            var query = URLComponents()
            query.path = "/authorize"
            query.queryItems = [
                URLQueryItem(name: "client_id", value: clientID ?? client),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "code_challenge_method", value: method),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "state", value: "gemini-test"),
                URLQueryItem(name: "resource", value: "https://neoy.example/mcp"),
            ]
            return service.handle(method: "GET", path: "/authorize", requestTarget: try XCTUnwrap(query.string),
                                  headers: headers, body: nil)
        }
        XCTAssertEqual(try authorize(service, other)?.status, 400)
        for uri in six {
            XCTAssertEqual(try authorize(service, uri, clientID: allID)?.status, 200)
            if uri != callback { XCTAssertEqual(try authorize(service, uri)?.status, 400) }
        }
        XCTAssertEqual(try authorize(service, other, clientID: allID)?.status, 400)
        XCTAssertEqual(try authorize(service, callback, clientID: "configured-client")?.status, 200)
        let invalidPKCE = try authorize(service, callback, "plain")
        XCTAssertEqual(invalidPKCE?.status, 302)
        XCTAssertTrue(invalidPKCE?.headers["Location"]?.contains("error=invalid_request") == true)
        func approve(_ token: String) throws -> NeoYOAuthHTTPResponse? {
            let response = try authorize(service, callback)
            XCTAssertEqual(response?.status, 200)
            XCTAssertTrue(response?.headers["Content-Security-Policy"]?.contains("form-action 'self';") == true)
            XCTAssertFalse(response?.headers["Content-Security-Policy"]?.contains("googleusercontent.com") == true)
            let html = String(decoding: try XCTUnwrap(response?.body), as: UTF8.self)
            let start = try XCTUnwrap(html.range(of: "name=\"rid\" value=\""))
            let end = try XCTUnwrap(html[start.upperBound...].firstIndex(of: "\""))
            return try post(service, "/authorize", ["rid": String(html[start.upperBound..<end]), "token": token])
        }
        XCTAssertEqual(try approve("wrong-token")?.status, 403)
        func exchange(_ redirect: String, _ verifier: String) throws -> NeoYOAuthHTTPResponse? {
            let approval = try approve(secret)
            XCTAssertEqual(approval?.status, 200)
            XCTAssertNil(approval?.headers["Location"])
            XCTAssertEqual(approval?.headers["Cache-Control"], "no-store")
            XCTAssertEqual(approval?.headers["Referrer-Policy"], "no-referrer")
            XCTAssertTrue(approval?.headers["Content-Security-Policy"]?.contains("form-action 'none'") == true)
            let page = String(decoding: try XCTUnwrap(approval?.body), as: UTF8.self)
            XCTAssertFalse(page.contains(secret))
            XCTAssertTrue(page.contains("http-equiv=\"refresh\""))
            let start = try XCTUnwrap(page.range(of: "href=\""))
            let end = try XCTUnwrap(page[start.upperBound...].firstIndex(of: "\""))
            let location = String(page[start.upperBound..<end]).replacingOccurrences(of: "&amp;", with: "&")
            XCTAssertTrue(page.contains("content=\"0;url=" + String(page[start.upperBound..<end]) + "\""))
            var url = try XCTUnwrap(URLComponents(string: location))
            let items = try XCTUnwrap(url.queryItems)
            XCTAssertEqual(items.first(where: { $0.name == "iss" })?.value, "https://neoy.example")
            XCTAssertEqual(items.first(where: { $0.name == "state" })?.value, "gemini-test")
            let code = try XCTUnwrap(items.first(where: { $0.name == "code" })?.value)
            url.query = nil
            XCTAssertEqual(url.string, callback)
            return try post(service, "/token", ["grant_type": "authorization_code", "client_id": client,
                                                "redirect_uri": redirect, "code": code, "code_verifier": verifier])
        }
        XCTAssertEqual(try exchange(other, verifier)?.status, 400)
        XCTAssertEqual(try exchange(callback, String(repeating: "b", count: 43))?.status, 400)
        let tokens = try exchange(callback, verifier)
        XCTAssertEqual(tokens?.status, 200)
        let access = try XCTUnwrap(json(tokens)["access_token"] as? String)
        XCTAssertTrue(service.isAuthorizedBearer(access))
        let restarted = NeoYOAuthService(clientID: "configured-client", consentToken: secret, stateURL: stateURL)
        XCTAssertTrue(restarted.isAuthorizedBearer(access))
        XCTAssertEqual(try authorize(restarted, callback)?.status, 200)
        XCTAssertEqual(try authorize(restarted, other)?.status, 400)
    }

    func testMuseOAuthCallbackRegistrationAllowsOnlyExactMetaURLs() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-muse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = NeoYOAuthService(
            clientID: "configured-client", consentToken: "test-static-token-0123456789abcdef",
            stateURL: directory.appendingPathComponent("native-oauth-state.json")
        )
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        func register(_ redirect: String) throws -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: "/register", requestTarget: "/register",
                headers: headers, body: try JSONSerialization.data(withJSONObject: [
                    "client_name": "Meta Muse", "redirect_uris": [redirect],
                    "token_endpoint_auth_method": "none",
                ]))
        }
        let callbacks = [
            "https://muse.ai/api/hatch/oauth/callback",
            "https://agent.meta.ai/api/hatch/oauth/callback",
        ]
        let store = NeoYOAuthRedirectStore(directory: directory)
        for callback in callbacks { try store.add(callback) }
        for callback in callbacks {
            let registration = try register(callback)
            XCTAssertEqual(registration?.status, 201, callback)
            let data = try XCTUnwrap(registration?.body)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let clientID = try XCTUnwrap(object["client_id"] as? String)
            var query = URLComponents()
            query.path = "/authorize"
            query.queryItems = [
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: callback),
                URLQueryItem(name: "code_challenge", value: String(repeating: "a", count: 43)),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
            ]
            let authorization = service.handle(method: "GET", path: "/authorize",
                requestTarget: try XCTUnwrap(query.string), headers: headers, body: nil)
            XCTAssertEqual(authorization?.status, 200, callback)
            let policy = authorization?.headers["Content-Security-Policy"] ?? ""
            XCTAssertTrue(policy.contains("https://agent.meta.ai"), callback)
            XCTAssertTrue(policy.contains("https://muse.ai"), callback)
            XCTAssertFalse(policy.contains("https://muse.ai.evil.example"), callback)
        }
        for invalid in [
            "http://muse.ai/api/hatch/oauth/callback",
            "https://muse.ai.evil.example/api/hatch/oauth/callback",
            "https://muse.ai/api/hatch/oauth/callback?next=evil",
            "https://muse.ai/api/hatch/oauth/callback/",
            "https://agent.meta.ai.evil.example/api/hatch/oauth/callback",
        ] {
            XCTAssertEqual(try register(invalid)?.status, 400, invalid)
        }
    }

    func testConfiguredOAuthCallbacksPersistAndRegisterWithoutRebuild() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-configurable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = NeoYOAuthRedirectStore(directory: directory)
        let service = NeoYOAuthService(
            clientID: "configured-client", consentToken: "test-static-token-0123456789abcdef",
            stateURL: directory.appendingPathComponent("state.json")
        )
        let callback = "https://example.app/oauth/callback"
        let body = try JSONSerialization.data(withJSONObject: [
            "client_name": "Future Agent", "redirect_uris": [callback],
            "token_endpoint_auth_method": "none",
        ])
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        func register() -> NeoYOAuthHTTPResponse? {
            service.handle(method: "POST", path: "/register", requestTarget: "/register",
                headers: headers, body: body)
        }
        XCTAssertEqual(register()?.status, 400)
        let defaults = try store.list()
        XCTAssertTrue(defaults.contains("https://claude.ai/api/mcp/auth_callback"))
        XCTAssertEqual(try store.add(callback), (defaults + [callback]).sorted())
        XCTAssertEqual(try NeoYOAuthRedirectStore(directory: directory).list(), (defaults + [callback]).sorted())
        let created = try XCTUnwrap(register())
        XCTAssertEqual(created.status, 201)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(created.body)) as? [String: Any])
        let clientID = try XCTUnwrap(json["client_id"] as? String)
        let target = "/authorize?response_type=code&client_id=\(clientID)"
            + "&redirect_uri=https%3A%2F%2Fexample.app%2Foauth%2Fcallback"
            + "&code_challenge=\(String(repeating: "a", count: 43))&code_challenge_method=S256"
        let authorized = service.handle(method: "GET", path: "/authorize", requestTarget: target,
            headers: headers, body: nil)
        XCTAssertEqual(authorized?.status, 200)
        XCTAssertTrue(authorized?.headers["Content-Security-Policy"]?.contains("form-action 'self' https://example.app;") == true)
        XCTAssertEqual(try store.remove(callback), defaults)
        XCTAssertEqual(register()?.status, 400)
        XCTAssertEqual(service.handle(method: "GET", path: "/authorize", requestTarget: target,
            headers: headers, body: nil)?.status, 400)
    }

    func testCallbackMigrationAndDefaultRemovalAreDurable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oauth-migration-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("oauth-redirects.json")
        let custom = "https://future.example/oauth/callback"
        let duplicate = "https://claude.ai/api/mcp/auth_callback"
        let relay = "https://oauth-redirect.googleusercontent.com/r/user_bound_custom-mcp-1234567890abcdef12345678"
        try JSONSerialization.data(withJSONObject: ["version": 1, "redirects": [custom, duplicate, relay]]).write(to: file)
        let store = NeoYOAuthRedirectStore(directory: directory)
        XCTAssertEqual(try store.rules().count, 10)
        XCTAssertTrue(store.allows(custom))
        XCTAssertTrue(store.usesGETNavigation(relay))
        XCTAssertTrue(try store.consentOrigins().contains(duplicate))
        XCTAssertEqual(store.setupRedirect(provider: "claude", requested: nil), duplicate)
        XCTAssertEqual(store.setupRedirect(provider: "gemini", requested: relay), relay)
        XCTAssertFalse(store.allows("https://chatgpt.com.evil.example/connector/oauth/a"))
        XCTAssertFalse(store.allows("https://chatgpt.com/connector/oauth/a?x=1"))
        XCTAssertFalse(store.allows("https://chatgpt.com/connector/oauth/%61"))
        XCTAssertTrue(store.allows("https://chatgpt.com/connector/oauth/a"))
        XCTAssertTrue(store.allows("http://127.0.0.1:65535/neo/oauth/callback"))
        XCTAssertFalse(store.allows("http://127.0.0.1:1023/neo/oauth/callback"))
        try store.remove("claude")
        try store.remove("chatgpt-connector")
        let reopened = NeoYOAuthRedirectStore(directory: directory)
        XCTAssertFalse(reopened.allows(duplicate))
        XCTAssertNil(reopened.setupRedirect(provider: "claude", requested: nil))
        XCTAssertFalse(reopened.allows("https://chatgpt.com/connector/oauth/a"))
        XCTAssertTrue(reopened.allows(custom))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.appendingPathExtension("migrated").path))
        let config = directory.appendingPathComponent("config.toml")
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).contains("[[mcp.oauth.callback_overrides]]"))
        try Data("malformed config".utf8).write(to: config)
        XCTAssertFalse(reopened.allows("https://grok.com/connectors-oauth-exchange-code/"))
        XCTAssertThrowsError(try reopened.rules())
    }

    func testFullTOMLMigrationKeepsOnlyDiffAndSources() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oauth-full-toml-\(UUID())")
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = NeoYOAuthRedirectStore(directory: directory)
        let defaults = try store.rules()
        let file = directory.appendingPathComponent("config.toml")
        let initial = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(initial.contains("mcp.oauth"))
        let only = initial + """

        [[mcp.oauth.callbacks]]
        id = "chatgpt"
        url = "https://chatgpt.com/connector_platform_oauth_redirect"
        setup_provider = "chatgpt"
        [[mcp.oauth.callbacks]]
        id = "claude"
        url = "https://claude.ai/api/mcp/auth_callback"
        setup_provider = "claude"
        consent_origin = true
        [[mcp.oauth.callbacks]]
        id = "custom"
        url = "https://custom.example/callback"
        """
        try Data(only.utf8).write(to: file)
        let snapshot = try store.ruleSources()
        XCTAssertEqual(snapshot.rules.count, 3)
        XCTAssertEqual(snapshot.sources, ["chatgpt":"builtin", "claude":"override", "custom":"custom"])
        XCTAssertFalse(store.allows("http://127.0.0.1:18765/neo/oauth/callback"))
        let migrated = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(migrated.contains("chatgpt.com"))
        XCTAssertFalse(migrated.contains("[[mcp.oauth.callbacks]]"))
        XCTAssertTrue(migrated.contains("disabled_callbacks"))
        XCTAssertTrue(migrated.contains("claude.ai"))
        XCTAssertEqual(defaults.count, 8)
        XCTAssertEqual(try store.ruleSources().rules, snapshot.rules)
    }

    func testV2MigrationDoesNotReseedDeletedDefaultsOrEmptyPolicy() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oauth-v2-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try prepareOAuthFixtureConfig(directory)
        let legacy = directory.appendingPathComponent("oauth-redirects.json")
        let url = "https://custom.example/callback"
        try JSONSerialization.data(withJSONObject: ["version": 2, "rules": [["id": "only", "url": url]]]).write(to: legacy)
        let store = NeoYOAuthRedirectStore(directory: directory)
        XCTAssertEqual(try store.list(), [url])
        XCTAssertFalse(store.allows("https://chatgpt.com/connector_platform_oauth_redirect"))
        try store.remove("only")
        XCTAssertEqual(try NeoYOAuthRedirectStore(directory: directory).rules().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testConfiguredOAuthCallbacksRejectUnsafeURLsAndMalformedState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-config-security-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = NeoYOAuthRedirectStore(directory: directory)
        for bad in [
            "http://example.com/oauth/callback", "https://example.com/",
            "https://example.com/oauth/callback?next=x", "https://example.com/oauth/callback#fragment",
            "https://example.com.evil.test:8443/oauth/callback", "https://*.example.com/oauth/callback",
            "https://user:password@example.com/oauth/callback", "https://localhost/oauth/callback",
        ] {
            XCTAssertThrowsError(try store.add(bad), bad)
        }
        XCTAssertEqual(try store.rules().count, 8)
        let file = directory.appendingPathComponent("config.toml")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("chatgpt.com"), "Defaults must not be persisted on read")
        // Valid TOML syntax, invalid OAuth policy must not fall back.
        try Data((text + "\n[[mcp.oauth.callback_overrides]]\nid = \"chatgpt\"\nurl = \"https://*.example.com/callback\"\n").utf8).write(to: file)
        XCTAssertThrowsError(try store.list())
        XCTAssertThrowsError(try store.add("https://example.app/oauth/callback"))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("*.example.com"),
                      "Invalid config must be preserved, not silently overwritten")
    }

    func testInteractiveAccessTokenSelfRenewsWithoutRefreshSecret() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-oauth-interactive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try prepareOAuthFixtureConfig(directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let state = directory.appendingPathComponent("native-oauth-state.json")
        let coreSecret = "test-static-token-0123456789abcdef"
        let service = NeoYOAuthService(clientID: "configured-client", consentToken: coreSecret, stateURL: state)
        let headers = ["host": "neoy.example", "x-forwarded-proto": "https"]
        func object(_ response: NeoYOAuthHTTPResponse?) throws -> [String: Any] {
            let data = try XCTUnwrap(response?.body)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let callbackURI = "http://127.0.0.1:8765/neo/oauth/callback"
        let registration = service.handle(method: "POST", path: "/register", requestTarget: "/register",
            headers: headers, body: try JSONSerialization.data(withJSONObject: [
                "client_name": "Z.ai interactive", "redirect_uris": [callbackURI],
                "token_endpoint_auth_method": "none",
            ]))
        let clientID = try XCTUnwrap(object(registration)["client_id"] as? String)
        let verifier = String(repeating: "a", count: 43)
        let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
        let challenge = digest.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var query = URLComponents()
        query.path = "/authorize"
        query.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: callbackURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: "test123"),
        ]
        let target = try XCTUnwrap(query.string)
        let authorization = service.handle(method: "GET", path: "/authorize", requestTarget: target, headers: headers, body: nil)
        XCTAssertEqual(authorization?.status, 200)
        let page = String(decoding: try XCTUnwrap(authorization?.body), as: UTF8.self)
        let ridPattern = try NSRegularExpression(pattern: "name=\"rid\" value=\"([^\"]+)\"")
        let match = try XCTUnwrap(ridPattern.firstMatch(in: page, range: NSRange(page.startIndex..., in: page)))
        let ridRange = try XCTUnwrap(Range(match.range(at: 1), in: page))
        let rid = String(page[ridRange])
        let approval = service.handle(method: "POST", path: "/authorize", requestTarget: "/authorize",
            headers: headers, body: Data("rid=\(rid)&token=\(coreSecret)".utf8))
        XCTAssertEqual(approval?.status, 302)
        let redirect = try XCTUnwrap(approval?.headers["Location"])
        let code = try XCTUnwrap(URLComponents(string: redirect)?.queryItems?.first(where: { $0.name == "code" })?.value)
        let tokenRequest = "grant_type=authorization_code&client_id=\(clientID)&code=\(code)&code_verifier=\(verifier)"
        let tokenResponse = service.handle(method: "POST", path: "/token", requestTarget: "/token",
            headers: headers, body: Data(tokenRequest.utf8))
        XCTAssertEqual(tokenResponse?.status, 200)
        let initial = try object(tokenResponse)
        let accessToken = try XCTUnwrap(initial["access_token"] as? String)
        XCTAssertEqual(initial["expires_in"] as? Int, 3600)
        XCTAssertEqual(initial["session_expires_in"] as? Int, 8 * 3600)
        XCTAssertNil(initial["refresh_token"], "Interactive clients must not receive 30-day refresh secrets")
        XCTAssertTrue(service.isAuthorizedBearer(accessToken))

        let renewedResponse = service.handle(method: "POST", path: "/token/renew", requestTarget: "/token/renew",
            headers: headers.merging(["authorization": "Bearer \(accessToken)"]) { _, value in value }, body: nil)
        XCTAssertEqual(renewedResponse?.status, 200)
        let renewed = try object(renewedResponse)
        let nextToken = try XCTUnwrap(renewed["access_token"] as? String)
        XCTAssertNotEqual(nextToken, accessToken)
        XCTAssertEqual(renewed["expires_in"] as? Int, 3600)
        XCTAssertLessThanOrEqual(renewed["session_expires_in"] as? Int ?? .max, 8 * 3600)
        XCTAssertNil(renewed["refresh_token"])
        XCTAssertFalse(service.isAuthorizedBearer(accessToken), "Previous token must be unusable after rotation")
        XCTAssertTrue(service.isAuthorizedBearer(nextToken))
        let repeated = service.handle(method: "POST", path: "/token/renew", requestTarget: "/token/renew",
            headers: headers.merging(["authorization": "Bearer \(accessToken)"]) { _, value in value }, body: nil)
        XCTAssertEqual(repeated?.status, 401)
        let operatorAttempt = service.handle(method: "POST", path: "/token/renew", requestTarget: "/token/renew",
            headers: headers.merging(["authorization": "Bearer \(coreSecret)"]) { _, value in value }, body: nil)
        XCTAssertEqual(operatorAttempt?.status, 401)

        // A persisted session past its original deadline must never re-open.
        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [String: Any])
        var accessRecords = try XCTUnwrap(stored["access"] as? [[String: Any]])
        XCTAssertEqual(accessRecords.count, 1)
        accessRecords[0]["renewUntil"] = Date().timeIntervalSince1970 - 10
        stored["access"] = accessRecords
        try JSONSerialization.data(withJSONObject: stored).write(to: state, options: .atomic)
        let restarted = NeoYOAuthService(clientID: "configured-client", consentToken: coreSecret, stateURL: state)
        let deadlineAttempt = restarted.handle(method: "POST", path: "/token/renew", requestTarget: "/token/renew",
            headers: headers.merging(["authorization": "Bearer \(nextToken)"]) { _, value in value }, body: nil)
        XCTAssertEqual(deadlineAttempt?.status, 401)
    }

    func testRegisteredNodeGrantRotationAndRevocationAreBoundToExactPairing() async throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("neo-node-oauth-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try prepareOAuthFixtureConfig(directory)
        defer{try? FileManager.default.removeItem(at:directory)}
        let nodes=NeoYNodeStore(file:directory.appendingPathComponent("trusted-nodes.json"))
        let node=NeoYNodeConfiguration(name:"fixture-work",url:"http://127.0.0.1:28789/mcp",kind:.neoNode,token:nil)
        try await nodes.upsert(node)
        let secret="test-only-master"
        let service=NeoYOAuthService(clientID:"configured",consentToken:secret,stateURL:directory.appendingPathComponent("oauth.json"))
        let headers=["host":"neoy.example","x-forwarded-proto":"https"]
        func request(_ path:String,_ fields:[String:String])->NeoYOAuthHTTPResponse?{
            var form=URLComponents();form.queryItems=fields.map{URLQueryItem(name:$0.key,value:$0.value)}
            return service.handle(method:"POST",path:path,requestTarget:path,headers:headers,
                body:Data((form.percentEncodedQuery ?? "").utf8))
        }
        func object(_ response:NeoYOAuthHTTPResponse?) throws -> [String:Any]{
            XCTAssertEqual(response?.status,200)
            return try XCTUnwrap(JSONSerialization.jsonObject(with:try XCTUnwrap(response?.body)) as? [String:Any])
        }
        func register(_ name:String)throws->String{
            let result=service.handle(method:"POST",path:"/register",requestTarget:"/register",headers:headers,
                body:try JSONSerialization.data(withJSONObject:["client_name":name,
                  "redirect_uris":["http://127.0.0.1:8765/neo/oauth/callback"],"token_endpoint_auth_method":"none"]))
            XCTAssertEqual(result?.status,201)
            let body=try XCTUnwrap(JSONSerialization.jsonObject(with:try XCTUnwrap(result?.body)) as? [String:Any])
            return try XCTUnwrap(body["client_id"] as? String)
        }
        func enroll(_ client:String)throws->[String:Any]{
            let verifier=String(repeating:"a",count:43)
            let challenge=Data(SHA256.hash(data:Data(verifier.utf8))).base64EncodedString()
                .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
            let callback="http://127.0.0.1:8765/neo/oauth/callback"
            var query=URLComponents();query.path="/authorize"
            query.queryItems=["response_type":"code","client_id":client,"redirect_uri":callback,
                "code_challenge":challenge,"code_challenge_method":"S256","resource":"https://neoy.example/mcp",
                "state":"fixture"].map{URLQueryItem(name:$0.key,value:$0.value)}
            let page=service.handle(method:"GET",path:"/authorize",requestTarget:try XCTUnwrap(query.string),headers:headers,body:nil)
            XCTAssertEqual(page?.status,200)
            let html=String(decoding:try XCTUnwrap(page?.body),as:UTF8.self)
            let match=try XCTUnwrap(html.range(of:"name=\"rid\" value=\""))
            let end=try XCTUnwrap(html[match.upperBound...].firstIndex(of:"\""))
            let rid=String(html[match.upperBound..<end])
            let approval=request("/authorize",["rid":rid,"token":secret])
            XCTAssertEqual(approval?.status,302)
            let location=try XCTUnwrap(approval?.headers["Location"])
            let code=try XCTUnwrap(URLComponents(string:location)?.queryItems?.first(where:{$0.name=="code"})?.value)
            return try object(request("/token",["grant_type":"authorization_code","client_id":client,
               "redirect_uri":callback,"code":code,"code_verifier":verifier]))
        }
        let client=try register("Neo registered node: fixture-work")
        let initial=try enroll(client)
        let access=try XCTUnwrap(initial["access_token"] as? String)
        let refresh=try XCTUnwrap(initial["refresh_token"] as? String)
        let principal=try XCTUnwrap(service.browserPrincipal(access,remember:true))
        XCTAssertTrue(service.browserPrincipalIsActive(principal))
        let wrong=try register("different-client")
        XCTAssertEqual(request("/token",["grant_type":"refresh_token","client_id":wrong,"refresh_token":refresh])?.status,400)
        let rotated=try object(request("/token",["grant_type":"refresh_token","client_id":client,"refresh_token":refresh]))
        let nextAccess=try XCTUnwrap(rotated["access_token"] as? String)
        let nextRefresh=try XCTUnwrap(rotated["refresh_token"] as? String)
        XCTAssertNotEqual(refresh,nextRefresh)
        XCTAssertTrue(service.browserPrincipalIsActive(principal))
        XCTAssertEqual(request("/token",["grant_type":"refresh_token","client_id":client,"refresh_token":refresh])?.status,400)
        // A second grant with the same DCR client must remain independent.
        let other=try enroll(client)
        let otherAccess=try XCTUnwrap(other["access_token"] as? String)
        XCTAssertEqual(request("/revoke",["token":nextRefresh,"revoke_grant":"true"])?.status,200)
        XCTAssertFalse(service.isAuthorizedBearer(access))
        XCTAssertFalse(service.isAuthorizedBearer(nextAccess))
        XCTAssertFalse(service.browserPrincipalIsActive(principal))
        XCTAssertTrue(service.isAuthorizedBearer(otherAccess))
        try await nodes.remove("fixture-work")
        XCTAssertFalse(service.isAuthorizedBearer(otherAccess))
        try await nodes.upsert(node)
        XCTAssertFalse(service.isAuthorizedBearer(otherAccess),"Re-pair must not revive a removed device grant")
        XCTAssertNotEqual(try register("Neo registered node: fixture-work"),client)
        let deviceID=UUID().uuidString
        let mobileClient=try register("Neo Mobile registered device: "+deviceID)
        let mobile=try enroll(mobileClient)
        XCTAssertTrue(service.isRegisteredMobileBearer(mobile["access_token"] as? String,deviceID:deviceID))
        XCTAssertTrue(service.isEnrolledMobileBearer(mobile["access_token"] as? String))
        XCTAssertFalse(service.isEnrolledMobileBearer(otherAccess), "Registered node grant is not a mobile grant")
        XCTAssertFalse(service.isEnrolledMobileBearer(secret), "Owner consent is not an enrolled mobile grant")
        XCTAssertFalse(service.isRegisteredMobileBearer(mobile["access_token"] as? String,deviceID:UUID().uuidString))
        XCTAssertTrue(NeoYMobileDeviceNotifications.allowed(path:NeoYMobileDeviceNotifications.registration,isLocal:false,headers:[:],
            masterAccessCode:secret,registeredMobileBearer:true))
        XCTAssertFalse(NeoYMobileDeviceNotifications.allowed(path:NeoYMobileDeviceNotifications.notify,isLocal:false,headers:[:],
            masterAccessCode:secret,registeredMobileBearer:true))
    }
}

/// Test-only fixture; production must use the installed shared config manager.
func prepareOAuthFixtureConfig(_ directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    let root = String(decoding: try encoder.encode(directory.path), as: UTF8.self)
    let file = directory.appendingPathComponent("config.toml")
    try Data("schemaVersion = 1\n[workspace]\nneoRoot = \(root)\n".utf8).write(to: file)
}
