import XCTest
@testable import NeoxApp

@MainActor
final class MasterConnectionStatusTests: XCTestCase {
    func testBonjourAbsenceDoesNotMeanOffline() {
        XCTAssertEqual(MasterConnectionStatus.value(nearby: false, authenticated: false,
                                               checked: false, hasCredential: true), "Remote")
        XCTAssertEqual(MasterConnectionStatus.value(nearby: false, authenticated: false,
                                               checked: false, hasCredential: false), "Remote")
    }

    func testAuthenticatedRemoteCanBeOnlineAwayFromWiFi() {
        XCTAssertEqual(MasterConnectionStatus.value(nearby: false, authenticated: true,
                                               checked: true, hasCredential: true), "Online")
        XCTAssertEqual(MasterConnectionStatus.value(nearby: true, authenticated: false,
                                               checked: false, hasCredential: false), "Pair needed")
        XCTAssertEqual(MasterConnectionStatus.value(nearby: true, authenticated: true,
                                               checked: true, hasCredential: true), "Online")
    }

    func testFailedCredentialProbeShowsProblemNotOfflineMac() {
        XCTAssertEqual(MasterConnectionStatus.value(nearby: false, authenticated: false,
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

@MainActor
final class RetiredNeoMasterHostMigrationTests: XCTestCase {
    func testLegacyFirstPartyAddressMigratesNonsecretSelectionsOnly() throws {
        let suite = "NeoRetiredOrigin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(RemoteMCPClient.retiredNeoEndpoint, forKey: "remoteMCPURL")
        defaults.set(["chengli":RemoteMCPClient.retiredNeoEndpoint,
                      "OtherMac":"https://other.example/mcp"],forKey:"neox.knownMastersV1")
        defaults.set([RemoteMCPClient.retiredNeoEndpoint,RemoteMCPClient.canonicalNeoEndpoint],forKey:"remoteMCPHistoryV1")
        XCTAssertTrue(RemoteMCPClient.migrateRetiredNeoPreferences(defaults))
        XCTAssertEqual(defaults.string(forKey:"remoteMCPURL"),RemoteMCPClient.canonicalNeoEndpoint)
        let known=try XCTUnwrap(defaults.dictionary(forKey:"neox.knownMastersV1") as? [String:String])
        XCTAssertEqual(known["chengli"],RemoteMCPClient.canonicalNeoEndpoint)
        XCTAssertEqual(known["OtherMac"],"https://other.example/mcp")
        XCTAssertEqual(defaults.stringArray(forKey:"remoteMCPHistoryV1"),[RemoteMCPClient.canonicalNeoEndpoint])
        XCTAssertTrue(defaults.bool(forKey:"neox.retiredNeoMasterMigratedV1"))
        XCTAssertFalse(RemoteMCPClient.migrateRetiredNeoPreferences(defaults),
                       "Migration must be idempotent and never touch Keychain credentials")
    }

    func testOtherPairedHostsAndUnrecognizedAliasesCannotBeRebound() throws {
        let suite = "NeoOtherMaster.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://other.example/mcp",forKey:"remoteMCPURL")
        XCTAssertFalse(RemoteMCPClient.migrateRetiredNeoPreferences(defaults))
        XCTAssertEqual(defaults.string(forKey:"remoteMCPURL"),"https://other.example/mcp")
        XCTAssertFalse(defaults.bool(forKey:"neox.retiredNeoMasterMigratedV1"))
    }

    func testRetiredHostCanonicalizationCannotBeEvadedByCaseOrTrailingDot() {
        XCTAssertTrue(RemoteMCPClient.isRetiredNeoEndpoint("https://neoy.qili2.com/mcp"))
        XCTAssertTrue(RemoteMCPClient.isRetiredNeoEndpoint("https://NEOY.QILI2.COM/mcp"))
        XCTAssertTrue(RemoteMCPClient.isRetiredNeoEndpoint("https://neoy.qili2.com./mcp"))
        XCTAssertFalse(RemoteMCPClient.isRetiredNeoEndpoint("https://neoy.qili2.com.evil.example/mcp"))
        XCTAssertFalse(RemoteMCPClient.isRetiredNeoEndpoint("http://neoy.qili2.com/mcp"))
        XCTAssertFalse(RemoteMCPClient.isRetiredNeoEndpoint("https://neoy.qili2.com:8443/mcp"))
        XCTAssertTrue(RemoteMCPClient.isRetiredNeoEndpoint("https://neo.qili2.com/mcp"))
        XCTAssertFalse(RemoteMCPClient.isRetiredNeoEndpoint("https://my.neo.qili2.com/mcp"))
    }

    func testRetiredHostNeverPreferredAsGenericBonjourURL() {
        XCTAssertEqual(RemoteMCPClient.preferredEndpoint(paired: nil,advertised:RemoteMCPClient.canonicalNeoEndpoint,
            fallback:RemoteMCPClient.canonicalNeoEndpoint),RemoteMCPClient.canonicalNeoEndpoint)
    }
}
