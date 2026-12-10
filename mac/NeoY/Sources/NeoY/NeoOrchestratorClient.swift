import Foundation

extension Notification.Name {
    static let neoSpriteOrchestratorActivity = Notification.Name("neoSpriteOrchestratorActivity")
}

/// Reuses the authenticated, local Orchestrator outbox shared with Neo Mobile.
/// Sprite does not create another agent, model service, or conversation thread.
@available(macOS 12.0, *)
struct NeoOrchestratorClient: Sendable {
    private let session: URLSession
    private let serviceURL: URL
    private let tokenFile: URL

    init(session: URLSession = .shared,
         serviceURL: URL = URL(string: "http://127.0.0.1:8769")!,
         tokenFile: URL = NeoYPaths.serviceConfigDirectory.appendingPathComponent("models/token")) {
        self.session = session
        self.serviceURL = serviceURL
        self.tokenFile = tokenFile
    }

    private func authorized(_ path: String, method: String, body: [String: Any]? = nil,
                            idempotencyKey: String? = nil) throws -> URLRequest {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: tokenFile.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
              let key = try? String(contentsOf: tokenFile, encoding: .utf8)
                  .trimmingCharacters(in: .whitespacesAndNewlines), key.count >= 24 else {
            throw URLError(.userAuthenticationRequired)
        }
        guard let url = URL(string: path, relativeTo: serviceURL)?.absoluteURL else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 8
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        return request
    }

    private func json(_ request: URLRequest, expected: Int) async throws -> [String: Any] {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == expected,
              data.count <= 2_000_000,
              let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.badServerResponse)
        }
        return value
    }

    static func requestID(correlationID: String) -> String? {
        let id = "sprite_" + correlationID
        guard (8...128).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        return id
    }

    func submit(text: String, correlationID: String) async throws -> String {
        guard let id = Self.requestID(correlationID: correlationID), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw URLError(.badURL)
        }
        let request = try authorized("/orchestrator-chat/messages", method: "POST",
                                      body: ["requestId": id, "text": text, "source": "sprite", "attachments": []],
                                      idempotencyKey: id)
        let receipt = try await json(request, expected: 202)
        guard receipt["requestId"] as? String == id,
              receipt["state"] as? String == "accepted" else { throw URLError(.badServerResponse) }
        return id
    }

    struct Answer: Sendable {
        let text: String
        let deliveryID: String
    }

    /// Long-lived Orchestrator feed: one authenticated SSE connection across all
    /// Sprite and phone messages, no polling for movement or activity. On an
    /// interrupted stream recover the cursor from /pending before reconnecting.
    func watchEvents(notify: @escaping @Sendable (String) -> Void) async {
        var cursor: Int? = nil
        var failures = 0
        while !Task.isCancelled {
            do {
                if cursor == nil {
                    let request = try authorized("/orchestrator-chat/pending?view=sprite", method: "GET")
                    let result = try await json(request, expected: 200)
                    cursor = result["cursor"] as? Int
                    guard cursor != nil else { throw URLError(.badServerResponse) }
                    // If Sprite reopens mid-mission, recover current activity
                    // from pending before opening the event stream. Only
                    // status strings are inspected; no conversation text is sent
                    // into the animation subsystem.
                    if let entries = result["pending"] as? [[String: Any]],
                       entries.contains(where: {
                           let status = $0["status"] as? String
                           return status == "queued" || status == "processing"
                       }) {
                        notify("processing")
                    }
                }
                var request = try authorized("/orchestrator-chat/events?cursor=\(cursor!)&view=sprite", method: "GET")
                request.timeoutInterval = 600
                let (bytes, response) = try await session.bytes(for: request)
                guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if response.statusCode == 409 {
                    cursor = nil
                    continue
                }
                guard response.statusCode == 200 else { throw URLError(.badServerResponse) }
                failures = 0
                var eventID: Int?
                var eventData = ""
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    if line.hasPrefix("id: ") {
                        eventID = Int(line.dropFirst(4))
                    } else if line.hasPrefix("data: ") {
                        // Never store the reply text on the sprite. Decode only
                        // the status, and discard the source envelope.
                        eventData = String(line.dropFirst(6))
                    } else if line.isEmpty {
                        if let id = eventID, id > (cursor ?? 0),
                           eventData.utf8.count <= 24_000,
                           let payload = eventData.data(using: .utf8),
                           let value = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
                           let status = value["status"] as? String {
                            cursor = id
                            switch status {
                            case "processing", "completed", "failed", "uncertain": notify(status)
                            default: break
                            }
                        }
                        eventID = nil
                        eventData = ""
                    }
                }
            } catch { failures += 1 }
            if Task.isCancelled { break }
            let delay = UInt64(min(8, 1 << min(failures, 3)))
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
        }
    }

    func acknowledge(_ deliveryID: String) async throws {
        guard deliveryID.hasPrefix("delivery_") else { throw URLError(.badURL) }
        let request = try authorized("/orchestrator-chat/ack", method: "POST",
                                     body: ["deliveryId": deliveryID])
        let reply = try await json(request, expected: 200)
        guard reply["deliveryId"] as? String == deliveryID,
              reply["acked"] as? Bool == true else { throw URLError(.badServerResponse) }
    }

    func awaitAnswer(requestID: String) async throws -> Answer {
        guard requestID.hasPrefix("sprite_") else { throw URLError(.badURL) }
        for _ in 0..<300 {
            try Task.checkCancellation()
            let request = try authorized("/orchestrator-chat/pending?requestId=\(requestID)", method: "GET")
            let pending = try await json(request, expected: 200)
            guard pending["accepted"] as? Bool == true else { throw URLError(.badServerResponse) }
            guard let matching = (pending["pending"] as? [[String: Any]])?.first(where: {
                $0["requestId"] as? String == requestID
            }), let status = matching["status"] as? String else {
                // ACK may have happened on the phone; never invent a reply.
                throw URLError(.badServerResponse)
            }
            switch status {
            case "completed":
                guard let message = matching["message"] as? [String: Any],
                      let answer = message["text"] as? String, !answer.isEmpty else { throw URLError(.badServerResponse) }
                guard let delivery = matching["deliveryId"] as? String,
                      delivery.hasPrefix("delivery_") else { throw URLError(.badServerResponse) }
                return Answer(text: answer, deliveryID: delivery)
            case "failed", "uncertain": throw URLError(.cannotParseResponse)
            case "queued", "processing": break
            default: throw URLError(.badServerResponse)
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw URLError(.timedOut)
    }
}
