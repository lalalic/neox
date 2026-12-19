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
    private init(method: String, route: String, data: Data?) {
        self.method = method; self.route = route; self.data = data
    }

    func withStagedDotsFiles(_ selected: NeoDotsTarget?, staged: [ChatLocalAttachment]) throws -> Self {
        guard route == "/dots-send", let data,
              var object = try JSONSerialization.jsonObject(with: data) as? [String:Any] else { return self }
        guard object["attachments"] == nil else { throw RemoteError.http(400) }
        guard let ids = object.removeValue(forKey:"attachmentIds") else { return self }
        guard let ids = ids as? [String], ids.count <= 3, Set(ids).count == ids.count,
              let selected, selected == NeoDotsTarget(object) else { throw RemoteError.http(409) }
        let matches = try ids.map { id -> ChatLocalAttachment in
            guard let item = staged.first(where: { $0.id == id }) else { throw RemoteError.http(409) }
            return item
        }
        guard matches.reduce(0, { $0 + $1.size }) <= 10 * 1024 * 1024 else { throw RemoteError.http(413) }
        object["attachments"] = try matches.map { item in
            let bytes = try Data(contentsOf: URL(fileURLWithPath:item.path))
            guard bytes.count == item.size, bytes.count <= 5 * 1024 * 1024 else { throw RemoteError.http(413) }
            return ["name":item.name,"data":bytes.base64EncodedString()]
        }
        return Self(method:method,route:route,data:try JSONSerialization.data(withJSONObject:object))
    }
    var gatewayPath: String { Self.prefix + route.dropFirst() }
}

struct NeoDotsTarget: Equatable {
    let seat: String, slot: Int, generation: Int
    var key: String { "\(seat):\(generation)" }
    init?(_ object: [String:Any]) {
        guard let seat=object["seatId"] as? String, seat.range(of:#"^[a-f0-9]{48}\z"#,options:.regularExpression) != nil,
              let slot=object["slot"] as? Int, (1...5).contains(slot),
              let generation=object["generation"] as? Int, generation > 0 else { return nil }
        self.seat=seat;self.slot=slot;self.generation=generation
    }
}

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
    private static var dotsSession: String?
    private static var dotsTarget: NeoDotsTarget?
    private static var dotsFiles: [ChatLocalAttachment] = []

    static func setDotsFiles(session: String, target: NeoDotsTarget?, files: [ChatLocalAttachment]) {
        dotsSession=session; dotsTarget=target; dotsFiles=files
    }

    static func bind(_ session: String, master: RemoteMCPClient) {
        guard active?.session != session || active?.master !== master else { return }
        active = Binding(session: session, epoch: UUID(), master: master)
    }

    static func unbind(_ session: String) {
        guard active?.session == session else { return }
        active = nil
        if dotsSession == session { dotsSession=nil; dotsTarget=nil; dotsFiles=[] }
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
                let outgoing = try request.withStagedDotsFiles(
                    dotsSession == session ? dotsTarget : nil, staged:dotsSession == session ? dotsFiles : [])
                let json = try await binding.master.authenticatedMobileREST(outgoing)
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
