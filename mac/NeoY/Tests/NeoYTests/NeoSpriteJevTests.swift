import AppKit
import XCTest
@testable import NeoY

@available(macOS 14.0, *)
final class NeoSpriteJevTests: XCTestCase {
    func testJevSelectsOnlyAllowedGesturesWithConfidence() throws {
        let good = try JSONSerialization.data(withJSONObject: [
            "answers": ["gesture": ["type": "choice", "choice": "jump", "confidence": 0.91]]
        ])
        XCTAssertEqual(NeoSpriteJev.parseChoice(good, mood: .completed), .jump)
        XCTAssertNil(NeoSpriteJev.parseChoice(good, mood: .working), "Jev may not override safety state")
        let low = try JSONSerialization.data(withJSONObject: [
            "answers": ["gesture": ["type": "choice", "choice": "jump", "confidence": 0.21]]
        ])
        XCTAssertNil(NeoSpriteJev.parseChoice(low, mood: .completed))
        XCTAssertNil(NeoSpriteJev.parseChoice(Data("not-json".utf8), mood: .completed))
    }
    func testChromeTabDestinationAndSitArrivalComeFromAllowlist() throws {
        let target = NeoSpriteScreenContext.Target(id: "c0", kind: .control,
            category: "web-button", region: "middle-center",
            bounds: CGRect(x: 500, y: 420, width: 98, height: 40))
        let context = NeoSpriteScreenContext(targets: [target],
            visible: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appPID: 1337, createdAt: Date(), chromeTabToken: 22)
        let answer: [String: Any] = ["answers": [
            "gesture": ["type": "choice", "choice": "glide", "confidence": 0.9],
            "destination": ["type": "choice", "choice": "c0", "confidence": 0.96],
            "arrival": ["type": "choice", "choice": "sit", "confidence": 0.97]
        ]]
        let data = try JSONSerialization.data(withJSONObject: answer)
        let d = try XCTUnwrap(NeoSpriteJev.parseDecision(data, mood: .idle, context: context))
        XCTAssertEqual(d.pose, .glide)
        XCTAssertEqual(d.targetID, "c0")
        XCTAssertEqual(d.arrival, .sit)
        let body = NeoSpriteJev.requestBody(mood: .idle, prior: .walk, context: context)
        let questions = try XCTUnwrap(body["questions"] as? [String: Any])
        XCTAssertEqual(Set(questions.keys), ["gesture", "destination", "arrival"])
        let remotePayload = String(data: try JSONSerialization.data(withJSONObject: body), encoding: .utf8)!
        XCTAssertFalse(remotePayload.contains("https://"))
        XCTAssertFalse(remotePayload.contains("1337"))
        XCTAssertFalse(remotePayload.contains("500"))
        XCTAssertFalse(remotePayload.contains("420"))
        XCTAssertFalse(remotePayload.contains("22"))
        XCTAssertTrue(remotePayload.contains("Active Chrome tab"))
        var wrong = answer
        var answers = wrong["answers"] as! [String: Any]
        answers["destination"] = ["type": "choice", "choice": "c999", "confidence": 0.99]
        wrong["answers"] = answers
        let rejected = try XCTUnwrap(NeoSpriteJev.parseDecision(try JSONSerialization.data(withJSONObject: wrong),
                                                                 mood: .idle, context: context))
        XCTAssertNil(rejected.targetID)
        XCTAssertNil(rejected.arrival)
    }

    func testStateInputCannotContainToolArgsOrRawUserContent() {
        XCTAssertEqual(NeoSpriteJev.moodLabel(.working), "operation_active")
        XCTAssertEqual(Set(NeoSpriteJev.allowed(.attention).keys), ["approach", "signal", "hover"])
        XCTAssertEqual(Set(NeoSpriteJev.allowed(.idle).keys),
                       ["stroll", "rest", "glide", "orbit", "hover"])
        XCTAssertEqual(NeoSpriteJev.allowed(.idle)["glide"], .glide)
        XCTAssertEqual(NeoSpriteJev.allowed(.idle)["orbit"], .orbit)
        XCTAssertEqual(NeoSpriteJev.allowed(.completed)["twirl"], .twirl)
        XCTAssertEqual(NeoSpriteJev.allowed(.attention)["signal"], .wave)
    }
}

@available(macOS 14.0, *)
private final class NeoSpriteJevHTTPFixture: URLProtocol {
    nonisolated(unsafe) static var verify: ((URLRequest) throws -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            if request.url?.path == "/decision/v1/token" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"),
                               "Bearer " + String(repeating: "a", count: 64))
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Neo-Decision-Scope"), "sprite")
                let payload = try JSONSerialization.data(withJSONObject: [
                    "access_token": "v1.test.signature", "expires_in": 3600, "scope": "sprite"
                ])
                let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                               httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            try Self.verify?(request)
            let reply: [String: Any] = ["answers": [
                "gesture": ["type": "choice", "choice": "glide", "confidence": 0.89],
                "destination": ["type": "choice", "choice": "c0", "confidence": 0.9],
                "arrival": ["type": "choice", "choice": "sit", "confidence": 0.99]
            ]]
            let data = try JSONSerialization.data(withJSONObject: reply)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}

@available(macOS 14.0, *)
extension NeoSpriteJevTests {
    func testJevHTTPActionEnginePicksChromeTabObjectAndSitsBesideIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory); NeoSpriteJevHTTPFixture.verify = nil }
        let key = directory.appendingPathComponent("key")
        try "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".write(to: key, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NeoSpriteJevHTTPFixture.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let target = NeoSpriteScreenContext.Target(id: "c0", kind: .control,
            category: "web-button", region: "middle-right", semantic: "play video",
            bounds: CGRect(x: 720, y: 420, width: 110, height: 40))
        let context = NeoSpriteScreenContext(targets: [target],
            visible: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appPID: 9876, createdAt: Date(), chromeTabToken: 123,
            chromeTabURL: "https://private.example/secret?token=PRIVATE123")
        NeoSpriteJevHTTPFixture.verify = { request in
            XCTAssertEqual(request.url?.host, "api.qili2.com")
            XCTAssertEqual(request.url?.path, "/decision/v1/decisions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Neo-Decision-Scope"), "sprite")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer v1.test.signature")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            var data = request.httpBody ?? Data()
            if data.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    data.append(contentsOf: buffer[0..<count])
                }
            }
            guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let questions = body["questions"] as? [String: Any] else {
                XCTFail("Jev action request must include structured questions"); return
            }
            XCTAssertEqual(body["model"] as? String, "typesafe/jev-1.14")
            XCTAssertEqual(Set(questions.keys), ["gesture", "destination", "arrival"])
            let payload = String(data: data, encoding: .utf8) ?? ""
            XCTAssertTrue(payload.contains("Active Chrome tab"))
            XCTAssertTrue(payload.contains("function play video"))
            XCTAssertFalse(payload.contains("private.example"))
            XCTAssertFalse(payload.contains("PRIVATE123"))
            XCTAssertFalse(payload.contains("9876"))
            XCTAssertFalse(payload.contains("720"))
            XCTAssertFalse(payload.contains("secret"))
        }
        let engine = NeoSpriteJev(session: session, keyFile: key)
        let decision = await engine.choose(mood: .idle, prior: .walk, context: context)
        let result = try XCTUnwrap(decision)
        XCTAssertEqual(result.pose, .glide)
        XCTAssertEqual(result.targetID, "c0")
        XCTAssertEqual(result.arrival, .sit)
        XCTAssertNotNil(context.destination(for: "c0", from: CGPoint(x: 120, y: 190),
                                            sprite: CGSize(width: 176, height: 196),
                                            currentPID: 9876))
    }
}
