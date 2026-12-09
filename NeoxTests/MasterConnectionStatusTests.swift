import XCTest
@testable import NeoxApp

@MainActor
final class MasterConnectionStatusTests: XCTestCase {
    func testBonjourAbsenceDoesNotMeanOffline() {
        XCTAssertEqual(StatusView.masterStatus(nearby: false, authenticated: false,
                                               checked: false, hasCredential: true), "Remote")
        XCTAssertEqual(StatusView.masterStatus(nearby: false, authenticated: false,
                                               checked: false, hasCredential: false), "Remote")
    }

    func testAuthenticatedRemoteCanBeOnlineAwayFromWiFi() {
        XCTAssertEqual(StatusView.masterStatus(nearby: false, authenticated: true,
                                               checked: true, hasCredential: true), "Online")
        XCTAssertEqual(StatusView.masterStatus(nearby: true, authenticated: false,
                                               checked: false, hasCredential: false), "Nearby")
    }

    func testFailedCredentialProbeShowsProblemNotOfflineMac() {
        XCTAssertEqual(StatusView.masterStatus(nearby: false, authenticated: false,
                                               checked: true, hasCredential: true), "Connection issue")
    }
    func testDesktopRequiresAllCredentialsBeforeConnecting() {
        XCTAssertTrue(RemoteControlView.configurationRequired(hasAddress: false, hasAccessCode: true, hasMacLogin: true))
        XCTAssertTrue(RemoteControlView.configurationRequired(hasAddress: true, hasAccessCode: false, hasMacLogin: true))
        XCTAssertTrue(RemoteControlView.configurationRequired(hasAddress: true, hasAccessCode: true, hasMacLogin: false))
        XCTAssertFalse(RemoteControlView.configurationRequired(hasAddress: true, hasAccessCode: true, hasMacLogin: true))
    }
    func testPreviouslyPairedAddressIsNotReplacedByBonjour() {
        XCTAssertEqual(RemoteMCPClient.preferredEndpoint(paired: "https://old.example/mcp",
            advertised: "https://new.example/mcp", fallback: ""), "https://old.example/mcp")
        XCTAssertEqual(RemoteMCPClient.preferredEndpoint(paired: nil,
            advertised: "https://new.example/mcp", fallback: ""), "https://new.example/mcp")
        XCTAssertEqual(RemoteMCPClient.preferredEndpoint(paired: nil,
            advertised: nil, fallback: ""), "")
    }
    func testRejectedAddressChangeDoesNotDiscardCurrentCredential() throws {
        let first = "https://paired.example.invalid/mcp"
        let client = RemoteMCPClient(testEndpoint: first, testBearer: "fixture-only")
        XCTAssertThrowsError(try client.saveConfiguration(url: "https://unpaired.example.invalid/mcp", token: ""))
        XCTAssertEqual(client.endpoint, first)
        XCTAssertTrue(client.hasCredential)
    }
    func testPinnedNodeCanDiscoverChangedOrigin() {
        XCTAssertEqual(RemoteMCPClient.preferredEndpoint(paired: "https://old.example/mcp",
            advertised: "https://new.example/mcp", fallback: "", hasNodePin: true), "https://new.example/mcp")
    }
}
