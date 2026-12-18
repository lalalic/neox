import Foundation

/// A bounded server action request. JS cannot choose the host, headers,
/// resource paths outside the app action namespace, or receive credentials.
struct NeoMobileRESTRequest {
    static let prefix = "/mobile/actions/"
    static let methods: Set<String> = ["GET", "POST", "PUT", "PATCH", "DELETE"]
    let method: String
    let route: String
    let data: Data?

    init(method: String, route: String, body: String) throws {
        guard Self.methods.contains(method), route.utf8.count <= 49,
              route.range(of: #"^/[a-z][a-z0-9-]{0,47}\z"#, options: .regularExpression) != nil,
              body.utf8.count <= 8192, let bytes = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              method != "GET" || object.isEmpty else { throw RemoteError.http(400) }
        self.method = method
        self.route = route
        self.data = method == "GET" ? nil : bytes
    }
    var gatewayPath: String { Self.prefix + route.dropFirst() }
}

#if NEO_RN_PILOT
/// Binding exists only while the selected Connector tab is eligible to act.
@MainActor
@objc(NeoMobileRESTSession)
final class NeoMobileRESTSession: NSObject {
    private struct Binding {
        let session: String
        let epoch: UUID
        let master: RemoteMCPClient
    }
    private static var active: Binding?
    private static var inFlight = 0

    static func bind(_ session: String, master: RemoteMCPClient) {
        guard active?.session != session || active?.master !== master else { return }
        active = Binding(session: session, epoch: UUID(), master: master)
    }

    static func unbind(_ session: String) {
        guard active?.session == session else { return }
        active = nil
    }

    @objc(callWithSession:method:route:body:completion:)
    static func call(session: String, method: String, route: String, body: String,
                     completion: @escaping (NSNumber, NSString?) -> Void) {
        guard let binding = active, session == binding.session else { completion(403, nil); return }
        guard inFlight < 4 else { completion(429, nil); return }
        guard let request = try? NeoMobileRESTRequest(method: method, route: route, body: body) else {
            completion(400, nil); return
        }
        inFlight += 1
        Task { @MainActor in
            defer { inFlight -= 1 }
            do {
                guard active?.epoch == binding.epoch else { completion(409, nil); return }
                let json = try await binding.master.authenticatedMobileREST(request)
                guard active?.epoch == binding.epoch else { completion(409, nil); return }
                completion(200, json as NSString)
            } catch RemoteError.http(let status) {
                completion(NSNumber(value: status), nil)
            } catch RemoteError.missingCredential {
                completion(403, nil)
            } catch {
                completion(502, nil)
            }
        }
    }
}
#endif
