import XCTest
@testable import NeoY

final class MobileDeviceNotificationsAuthorizationTests: XCTestCase {
    private let master = "existing-master-access-code"

    func testDeviceRegistrationRequiresMasterAccessCode() {
        let path = NeoYMobileDeviceNotifications.registration
        XCTAssertTrue(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: false,
            headers: ["authorization": "Bearer \(master)"], masterAccessCode: master))
        XCTAssertFalse(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: false,
            headers: ["authorization": "Bearer oauth-client-token"], masterAccessCode: master))
        XCTAssertFalse(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: true,
            headers: [:], masterAccessCode: master))
    }

    func testEscalationAcquisitionRequiresOwnerOrEnrolledMobile() {
        let path = NeoYMobileDeviceNotifications.acquireEscalations
        XCTAssertTrue(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: false,
            headers: ["authorization": "Bearer \(master)"], masterAccessCode: master))
        XCTAssertTrue(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: false,
            headers: ["authorization": "Bearer enrolled"], masterAccessCode: master, registeredMobileBearer: true))
        XCTAssertFalse(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: false,
            headers: ["authorization": "Bearer generic"], masterAccessCode: master))
    }

    func testEscalationPersistsBeforeAPNsAndAcknowledgesPerDevice() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = UUID().uuidString.lowercased()
        let second = UUID().uuidString.lowercased()
        let id = UUID().uuidString.lowercased()
        func data(_ value: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: value)
        }
        func object(_ response: HTTPRouteResponse) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(response.body)) as? [String: Any])
        }
        let store = DeviceStore(base: folder)
        for device in [first, second] {
            let registered = await store.registerDevice(try data(["deviceId": device]))
            XCTAssertEqual(registered.status, 200)
        }
        let notification = try data(["id": id, "title": "Action required", "body": "Check chat",
                                     "payload": ["escalationId": id, "neoNotificationId": id]])
        let submitted = await store.sendNotification(notification)
        XCTAssertEqual(try object(submitted)["accepted"] as? Bool, false)
        let restarted = DeviceStore(base: folder)
        let request = try data(["deviceId": first, "ackIds": []])
        let pending = try object(await restarted.acquireEscalations(request))
        XCTAssertEqual((pending["messages"] as? [[String: Any]])?.first?["id"] as? String, id)
        let ack = try data(["deviceId": first, "ackIds": [id]])
        let acknowledged = try object(await restarted.acquireEscalations(ack))
        XCTAssertEqual(acknowledged["acked"] as? [String], [id])
        XCTAssertEqual((acknowledged["messages"] as? [[String: Any]])?.count, 0)
        _ = await restarted.sendNotification(notification)
        let replay = try object(await restarted.acquireEscalations(request))
        XCTAssertEqual((replay["messages"] as? [[String: Any]])?.count, 0)
        let other = try object(await restarted.acquireEscalations(try data(["deviceId": second, "ackIds": []])))
        XCTAssertEqual((other["messages"] as? [[String: Any]])?.first?["id"] as? String, id)
        let unauthorized = await restarted.acquireEscalations(try data(["deviceId": UUID().uuidString, "ackIds": []]))
        XCTAssertEqual(unauthorized.status, 403)
    }

    func testNotificationSendIsLoopbackOnlyWithoutProxyOrBrowserOrigin() {
        let path = NeoYMobileDeviceNotifications.notify
        XCTAssertTrue(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: true,
            headers: ["host": "127.0.0.1:6767"], masterAccessCode: master))
        for headers in [
            ["host": "neo.example.com"],
            ["host": "127.0.0.1:6767", "x-forwarded-for": "192.0.2.1"],
            ["host": "127.0.0.1:6767", "cf-ray": "test"],
            ["host": "127.0.0.1:6767", "origin": "https://evil.example"],
        ] {
            XCTAssertFalse(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: true,
                headers: headers, masterAccessCode: master))
        }
        XCTAssertFalse(NeoYMobileDeviceNotifications.allowed(path: path, isLocal: false,
            headers: ["host": "127.0.0.1:6767"], masterAccessCode: master))
    }

    func testNotificationRoutesDoNotPublishAsCoreMCPTools() {
        XCTAssertFalse(NeoYCoreRuntime.toolNames.contains("review"))
        XCTAssertFalse(NeoYRemoteToolCatalog.coreToolNames.contains("review"))
        XCTAssertEqual(NeoYMobileDeviceNotifications.actions.count, 3)
        XCTAssertTrue(MCPServer.requiresMasterCode("markcut.review.preview.acquire"))
        XCTAssertTrue(MCPServer.requiresMasterCode("review.preview.acquire"))
        XCTAssertFalse(MCPServer.requiresMasterCode("markcut.review.preview"))
    }
}
