import Foundation
import CryptoKit
import Security

/// The same native NeoY OAuth issuer used by the Harness. No Mobile-specific
/// token issuer. The existing saved Master access code is used once for PKCE
/// enrollment, and never exported to a different origin.
struct NeoMobileOAuthGrant: Codable, Sendable {
    let origin: String
    let clientID: String
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date

    var needsRefresh: Bool { expiresAt.timeIntervalSinceNow <= 120 }
}

enum NeoMobileOAuthError: LocalizedError {
    case invalidIssuer, invalidResponse, http(Int), randomUnavailable, pairingDenied, pairingTimedOut
    var errorDescription: String? {
        switch self {
        case .invalidIssuer: "The saved Neo Master OAuth issuer is invalid."
        case .invalidResponse: "Neo Master returned an invalid OAuth response."
        case .http(let status): "Neo Master authentication failed (HTTP \(status))."
        case .randomUnavailable: "Secure credential generation is unavailable."
        case .pairingDenied: "Pairing was declined on the Mac."
        case .pairingTimedOut: "The Mac did not approve pairing in time."
        }
    }
}
final class NeoMobileOAuthNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
enum NeoMobileOAuth {
    static let callback = "http://127.0.0.1:8765/neo/oauth/callback"
    private struct Enrollment: Sendable {
        let clientID: String
        let rid: String
        let verifier: String
        let state: String
    }

    static func origin(for endpoint: String) throws -> String {
        guard let url=URL(string:endpoint),var c=URLComponents(url:url,resolvingAgainstBaseURL:false),
              c.scheme=="https",c.host != nil,c.user==nil,c.password==nil,
              c.query==nil,c.fragment==nil,(c.path=="/mcp"||c.path=="/"||c.path.isEmpty)
        else{throw NeoMobileOAuthError.invalidIssuer}
        c.path=""
        guard let result=c.url?.absoluteString else{throw NeoMobileOAuthError.invalidIssuer}
        return result
    }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-")
            .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    private static func random() throws -> String {
        var bytes=[UInt8](repeating:0,count:32)
        guard SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes)==errSecSuccess else{throw NeoMobileOAuthError.randomUnavailable}
        return base64URL(Data(bytes))
    }
    private static func form(_ fields:[String:String])->Data {
        // URLComponents query encoding leaves '+' unescaped. Encode all
        // non-unreserved bytes to keep form decoding unambiguous.
        let allowed=CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(fields.sorted{$0.key<$1.key}.map{key,value in
            key.addingPercentEncoding(withAllowedCharacters:allowed)!+"="+value.addingPercentEncoding(withAllowedCharacters:allowed)!
        }.joined(separator:"&").utf8)
    }
    private static func send(_ origin:String,_ path:String,method:String="POST",data:Data?=nil,
                             type:String="application/x-www-form-urlencoded") async throws -> (Data,HTTPURLResponse) {
        guard (try? self.origin(for:origin))==origin,let url=URL(string:origin+path) else{throw NeoMobileOAuthError.invalidIssuer}
        var request=URLRequest(url:url);request.httpMethod=method;request.httpBody=data
        request.timeoutInterval=15
        request.setValue(type,forHTTPHeaderField:"Content-Type")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        let config=URLSessionConfiguration.ephemeral;config.httpShouldSetCookies=false;config.urlCache=nil
        let session=URLSession(configuration:config,delegate:NeoMobileOAuthNoRedirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        let (bytes,response)=try await session.data(for:request)
        guard let http=response as? HTTPURLResponse,bytes.count<=1_048_576 else{throw NeoMobileOAuthError.invalidResponse}
        return (bytes,http)
    }
    private static func object(_ data:Data,_ response:HTTPURLResponse,status:Int) throws -> [String:Any] {
        guard response.statusCode==status else{throw NeoMobileOAuthError.http(response.statusCode)}
        guard let result=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw NeoMobileOAuthError.invalidResponse}
        return result
    }
    private static func grant(_ data:Data,_ response:HTTPURLResponse,origin:String,client:String) throws -> NeoMobileOAuthGrant {
        let result=try object(data,response,status:200)
        guard let access=result["access_token"] as? String,!access.isEmpty,
              let refresh=result["refresh_token"] as? String,!refresh.isEmpty,
              let ttl=result["expires_in"] as? Int,(1...3600).contains(ttl) else{throw NeoMobileOAuthError.invalidResponse}
        return NeoMobileOAuthGrant(origin:origin,clientID:client,accessToken:access,refreshToken:refresh,
                                   expiresAt:Date().addingTimeInterval(TimeInterval(ttl)))
    }
    private static func beginEnrollment(origin: String, deviceID: String) async throws -> Enrollment {
        let verifier = try random(), state = try random()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let registration = try JSONSerialization.data(withJSONObject: [
            "client_name": "Neo Mobile registered device: " + deviceID,
            "redirect_uris": [callback], "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"], "token_endpoint_auth_method": "none"
        ])
        let (registered, registrationResponse) = try await send(origin, "/register", data: registration, type: "application/json")
        let registrationObject = try object(registered, registrationResponse, status: 201)
        guard let client = registrationObject["client_id"] as? String, !client.isEmpty else { throw NeoMobileOAuthError.invalidResponse }
        let query = form(["response_type": "code", "client_id": client, "redirect_uri": callback,
                          "code_challenge": challenge, "code_challenge_method": "S256", "scope": "mcp",
                          "resource": origin + "/mcp", "state": state])
        let (page, response) = try await send(origin, "/authorize?" + String(decoding: query, as: UTF8.self), method: "GET")
        guard response.statusCode == 200 else { throw NeoMobileOAuthError.http(response.statusCode) }
        let html = String(decoding: page, as: UTF8.self)
        guard let match = html.range(of: "name=\"rid\" value=\""),
              let end = html[match.upperBound...].firstIndex(of: "\"") else { throw NeoMobileOAuthError.invalidResponse }
        let rid = String(html[match.upperBound..<end])
        guard !rid.isEmpty, rid.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 95 }) else {
            throw NeoMobileOAuthError.invalidResponse
        }
        return Enrollment(clientID: client, rid: rid, verifier: verifier, state: state)
    }
    private static func callbackCode(_ response: HTTPURLResponse, state: String, origin: String) throws -> String {
        guard response.statusCode == 302, let location = response.value(forHTTPHeaderField: "Location"),
              let redirect = URLComponents(string: location), let expected = URLComponents(string: callback),
              redirect.scheme == expected.scheme, redirect.host == expected.host, redirect.port == expected.port,
              redirect.path == expected.path, redirect.user == nil, redirect.password == nil, redirect.fragment == nil
        else { throw NeoMobileOAuthError.invalidResponse }
        func parameter(_ name: String) -> String? {
            let items = redirect.queryItems?.filter { $0.name == name } ?? []
            return items.count == 1 ? items[0].value : nil
        }
        guard parameter("state") == state, parameter("iss") == origin,
              let code = parameter("code"), !code.isEmpty else { throw NeoMobileOAuthError.invalidResponse }
        return code
    }
    private static func exchange(_ code: String, enrollment: Enrollment, origin: String) async throws -> NeoMobileOAuthGrant {
        let (tokens, response) = try await send(origin, "/token", data: form([
            "grant_type": "authorization_code", "client_id": enrollment.clientID, "redirect_uri": callback,
            "code": code, "code_verifier": enrollment.verifier
        ]))
        return try grant(tokens, response, origin: origin, client: enrollment.clientID)
    }
    private static func isPairTicket(_ value: String) -> Bool {
        if value.utf8.count == 64, value.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }) { return true }
        guard value.utf8.count == 43, value.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 95 }) else { return false }
        let base64 = value.replacing("-", with: "+").replacing("_", with: "/") + "="
        return Data(base64Encoded: base64)?.count == 32
    }
    static func pairWithMacApproval(endpoint: String, deviceID: String,
                                    isCurrent: @MainActor @Sendable () -> Bool,
                                    onVerificationCode: @MainActor @Sendable (String) -> Void) async throws -> NeoMobileOAuthGrant {
        let issuer = try origin(for: endpoint)
        guard UUID(uuidString: deviceID) != nil else { throw NeoMobileOAuthError.invalidResponse }
        let enrollment = try await beginEnrollment(origin: issuer, deviceID: deviceID)
        guard await isCurrent() else { throw CancellationError() }
        var bytes = [UInt8](repeating: 0, count: 4)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw NeoMobileOAuthError.randomUnavailable }
        let value = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        let verificationCode = String(format: "%06u", value % 1_000_000)
        await onVerificationCode(verificationCode)
        let body = try JSONSerialization.data(withJSONObject: [
            "rid": enrollment.rid, "device_id": deviceID, "verification_code": verificationCode
        ])
        let (requestData, requestResponse) = try await send(issuer, "/mobile/pair/request", data: body, type: "application/json")
        guard await isCurrent() else { throw CancellationError() }
        guard [200, 201, 202].contains(requestResponse.statusCode),
              let requestObject = try JSONSerialization.jsonObject(with: requestData) as? [String: Any] else {
            throw NeoMobileOAuthError.http(requestResponse.statusCode)
        }
        guard let ticket = requestObject["id"] as? String, isPairTicket(ticket) else { throw NeoMobileOAuthError.invalidResponse }
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            var components = URLComponents(string: issuer + "/mobile/pair/status")
            components?.queryItems = [URLQueryItem(name: "id", value: ticket)]
            guard let path = components?.percentEncodedPath,
                  let query = components?.percentEncodedQuery else { throw NeoMobileOAuthError.invalidIssuer }
            let (statusData, statusResponse) = try await send(issuer, path + "?" + query, method: "GET")
            guard await isCurrent() else { throw CancellationError() }
            let status = try object(statusData, statusResponse, status: 200)
            switch status["status"] as? String {
            case "pending": try await Task.sleep(for: .seconds(1))
            case "denied": throw NeoMobileOAuthError.pairingDenied
            case "approved":
                guard let voucher = status["voucher"] as? String, !voucher.isEmpty else { throw NeoMobileOAuthError.invalidResponse }
                let (_, authorizationResponse) = try await send(issuer, "/authorize", data: form(["rid": enrollment.rid, "token": voucher]))
                guard await isCurrent() else { throw CancellationError() }
                let code = try callbackCode(authorizationResponse, state: enrollment.state, origin: issuer)
                let grant = try await exchange(code, enrollment: enrollment, origin: issuer)
                guard await isCurrent() else { try? await revoke(grant); throw CancellationError() }
                return grant
            default: throw NeoMobileOAuthError.invalidResponse
            }
        }
        throw NeoMobileOAuthError.pairingTimedOut
    }
    static func enroll(endpoint:String,operatorCode:String,deviceID:String) async throws -> NeoMobileOAuthGrant {
        let issuer=try origin(for:endpoint)
        guard UUID(uuidString:deviceID) != nil else{throw NeoMobileOAuthError.invalidResponse}
        let enrollment = try await beginEnrollment(origin: issuer, deviceID: deviceID)
        let (_, response) = try await send(issuer, "/authorize", data: form(["rid": enrollment.rid, "token": operatorCode]))
        let code = try callbackCode(response, state: enrollment.state, origin: issuer)
        return try await exchange(code, enrollment: enrollment, origin: issuer)
    }
    static func refresh(_ current:NeoMobileOAuthGrant) async throws -> NeoMobileOAuthGrant {
        let (data,response)=try await send(current.origin,"/token",data:form([
            "grant_type":"refresh_token","client_id":current.clientID,"refresh_token":current.refreshToken]))
        let next=try grant(data,response,origin:current.origin,client:current.clientID)
        guard next.refreshToken != current.refreshToken else{throw NeoMobileOAuthError.invalidResponse}
        return next
    }
    static func revoke(_ grant:NeoMobileOAuthGrant) async throws {
        for (token,wholeGrant) in [(grant.refreshToken,true),(grant.accessToken,false)]{
            let (_,response)=try await send(grant.origin,"/revoke",data:form(["token":token,"revoke_grant":wholeGrant ? "true":"false"]))
            guard response.statusCode==200 else{throw NeoMobileOAuthError.http(response.statusCode)}
        }
    }
}
