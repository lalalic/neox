import Foundation
import XCTest
@testable import NeoY

private final class NeoEnrollmentFixture: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type":"application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = Self.status == 200
            ? #"{"enrolled":true,"id":"personal-home98","label":"home98"}"#
            : #"{"error":"temporarily_unavailable"}"#
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class NeoEnrollmentTests: XCTestCase {
    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NeoEnroll-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let invite = dir.appendingPathComponent("enrollment.invite")
        try String(repeating:"a",count:64).write(to:invite,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:invite.path)
        return dir
    }
    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NeoEnrollmentFixture.self]
        return URLSession(configuration:config)
    }
    func testEnrollmentStoresPrivateKeyAndNeverSendsItToServer() async throws {
        let dir = try directory()
        defer {try? FileManager.default.removeItem(at:dir)}
        NeoEnrollmentFixture.status = 200
        NeoEnrollmentFixture.requests = []
        let transport = session()
        defer {transport.invalidateAndCancel()}
        let succeeded = await NeoEnrollment.enrollIfInvited(
            identityDirectory:dir,session:transport,
            endpoint:URL(string:"https://api.qili2.com/decision/v1/enroll")!,
            configureRelay:false)
        XCTAssertTrue(succeeded)
        let identity=dir.appendingPathComponent("api-key")
        let saved=try String(contentsOf:identity,encoding:.utf8)
        XCTAssertEqual(saved.count,64)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath:identity.path)[.posixPermissions] as! NSNumber).intValue,0o600)
        XCTAssertFalse(FileManager.default.fileExists(atPath:dir.appendingPathComponent("enrollment.invite").path))
        let request=try XCTUnwrap(NeoEnrollmentFixture.requests.first)
        XCTAssertEqual(request.httpMethod,"POST")
        XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),
                       "Bearer "+String(repeating:"a",count:64))
        var body=request.httpBody ?? Data()
        if body.isEmpty, let stream=request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer=[UInt8](repeating:0,count:4096)
            while stream.hasBytesAvailable {
                let count=stream.read(&buffer,maxLength:buffer.count)
                guard count>0 else {break}
                body.append(contentsOf:buffer[0..<count])
            }
        }
        XCTAssertFalse(body.isEmpty)
        let digest=try XCTUnwrap((try JSONSerialization.jsonObject(with:body) as? [String:Any])?["keyHash"] as? String)
        XCTAssertEqual(digest.count,64)
        XCTAssertFalse(String(data:body,encoding:.utf8)!.contains(saved))
    }
    func testFailedEnrollmentPreservesSameKeyForSafeRetry() async throws {
        let dir=try directory()
        defer {try? FileManager.default.removeItem(at:dir)}
        let transport=session()
        defer {transport.invalidateAndCancel()}
        NeoEnrollmentFixture.requests=[]
        NeoEnrollmentFixture.status=503
        let first=await NeoEnrollment.enrollIfInvited(identityDirectory:dir,session:transport,configureRelay:false)
        XCTAssertFalse(first)
        let pending=dir.appendingPathComponent(".pending-api-key")
        XCTAssertTrue(FileManager.default.fileExists(atPath:pending.path))
        let key=try String(contentsOf:pending,encoding:.utf8)
        NeoEnrollmentFixture.status=200
        let second=await NeoEnrollment.enrollIfInvited(identityDirectory:dir,session:transport,configureRelay:false)
        XCTAssertTrue(second)
        XCTAssertEqual(try String(contentsOf:dir.appendingPathComponent("api-key"),encoding:.utf8),key)
        XCTAssertEqual(NeoEnrollmentFixture.requests.count,2)
    }
    func testExistingIdentityNeverOverwritten() async throws {
        let dir=try directory()
        defer {try? FileManager.default.removeItem(at:dir)}
        let identity=dir.appendingPathComponent("api-key")
        try String(repeating:"b",count:64).write(to:identity,atomically:true,encoding:.utf8)
        NeoEnrollmentFixture.requests=[]
        let result=await NeoEnrollment.enrollIfInvited(identityDirectory:dir,configureRelay:false)
        XCTAssertFalse(result)
        XCTAssertTrue(NeoEnrollmentFixture.requests.isEmpty)
        XCTAssertEqual(try String(contentsOf:identity,encoding:.utf8),String(repeating:"b",count:64))
    }
}
