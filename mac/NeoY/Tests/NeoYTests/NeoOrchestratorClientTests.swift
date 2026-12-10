import Foundation
import XCTest
@testable import NeoY

@available(macOS 14.0, *)
final class NeoOrchestratorClientTests: XCTestCase {
    private final class StubProtocol: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, [String: Any]))?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            do {
                guard let (status, body) = try Self.handler?(request), let url = request.url,
                      let response = HTTPURLResponse(url: url, statusCode: status,
                          httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
                    throw URLError(.badServerResponse)
                }
                let data = try JSONSerialization.data(withJSONObject: body)
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
        override func stopLoading() {}
    }

    func testMacSpriteSubmitsToSameOrchestratorRouteAsNeoMobile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("neo-orchestrator-client-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root); Self.StubProtocol.handler = nil }
        let tokenFile = root.appendingPathComponent("token")
        try "test-token-012345678901234567890123".write(to: tokenFile,
                         atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFile.path)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let id = try XCTUnwrap(NeoOrchestratorClient.requestID(correlationID: "trace-456"))
        StubProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/orchestrator-chat/messages")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), id)
            XCTAssertTrue((request.value(forHTTPHeaderField: "Authorization") ?? "").hasPrefix("Bearer "))
            var bodyData = request.httpBody ?? Data()
            if bodyData.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 8192)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count > 0 else { break }
                    bodyData.append(contentsOf: buffer[0..<count])
                }
            }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            XCTAssertEqual(body["source"] as? String, "sprite")
            XCTAssertEqual(body["text"] as? String, "你好 Neo")
            XCTAssertEqual(body["requestId"] as? String, id)
            return (202, ["requestId": id, "state": "accepted", "status": "queued"])
        }
        let client = NeoOrchestratorClient(session: session,
            serviceURL: URL(string: "http://127.0.0.1:8769")!, tokenFile: tokenFile)
        let accepted = try await client.submit(text: "你好 Neo", correlationID: "trace-456")
        XCTAssertEqual(accepted, id)
        XCTAssertNil(NeoOrchestratorClient.requestID(correlationID: "invalid path/escape"))
    }
}
