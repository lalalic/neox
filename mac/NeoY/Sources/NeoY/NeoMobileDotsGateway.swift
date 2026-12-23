import CoreFoundation
import Foundation

/// Adapter for the existing Dots workspace. The phone never receives a Dots
/// browser capability, bridge key, archived transcript, or loopback address.
enum NeoMobileDotsGateway {
    static let methods = ["/mobile/actions/dots-agents": "GET", "/mobile/actions/dots-thread": "POST",
                          "/mobile/actions/dots-send": "POST", "/mobile/actions/dots-clear": "POST"]

    struct Call {
        let route: String
        let body: Data?
    }

    static func call(path: String, body: Data?) -> Call? {
        if path == "/mobile/actions/dots-agents" {
            return (body?.isEmpty ?? true) ? Call(route: "mobile-agents", body: nil) : nil
        }
        guard let body, body.count <= (path == "/mobile/actions/dots-send" ? 14 * 1024 * 1024 : 16_384),
              let fields = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let seat = fields["seatId"] as? String, validID(seat),
              let slot = fields["slot"] as? Int, (1...99_999).contains(slot), // Neos host bands: muse.1 = 1001
              let generation = fields["generation"] as? Int, generation > 0 else { return nil }
        let tuple: [String: Any] = ["seatId": seat, "slot": slot, "generation": generation]
        if path == "/mobile/actions/dots-thread" && Set(fields.keys) == Set(tuple.keys) {
            return Call(route: "mobile-thread", body: try? JSONSerialization.data(withJSONObject: tuple))
        }
        if path == "/mobile/actions/dots-clear", Set(fields.keys) == Set(tuple.keys).union(["confirmed"]),
           let confirmed = fields["confirmed"] as? NSNumber,
           CFGetTypeID(confirmed) == CFBooleanGetTypeID(), confirmed.boolValue {
            var confirmation=tuple
            confirmation["confirmed"]=true
            return Call(route:"close",body:try? JSONSerialization.data(withJSONObject:confirmation))
        }

        guard path == "/mobile/actions/dots-send",
              Set(fields.keys).subtracting(["attachments"]) == Set(["seatId", "slot", "generation", "questionId", "text", "requestId"]),
              let text = fields["text"] as? String, text.utf8.count <= 8_000,
              let requestID = fields["requestId"] as? String,
              requestID.range(of: #"^[A-Za-z0-9_-]{1,96}\z"#, options: .regularExpression) != nil else { return nil }
        let files = fields["attachments"] ?? [[String:String]]()
        guard let attachments = files as? [[String:String]], attachments.count <= 3,
              attachments.allSatisfy({ Set($0.keys) == Set(["name","data"]) &&
                  ($0["name"]?.utf8.count ?? 0) <= 512 && ($0["data"]?.utf8.count ?? 0) <= 6_990_508 }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return nil }
        var message = tuple
        message["attachments"] = attachments
        message["composer"] = 1
        let route: String
        if let question = fields["questionId"] as? String, validID(question) {
            route = "answer"
            message["questionId"] = question
            message["answer"] = text
        } else if fields["questionId"] is NSNull {
            route = "steer"
            message["requestId"] = requestID
            message["text"] = text
        } else { return nil }
        return Call(route: route, body: try? JSONSerialization.data(withJSONObject: message))
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count == 48 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
