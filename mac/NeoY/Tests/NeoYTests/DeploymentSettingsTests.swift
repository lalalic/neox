import XCTest
@testable import NeoY

final class DeploymentSettingsTests: XCTestCase {
    func testDirectPersonalDomainUsesSamePublicAndTunnelDNSHost() throws {
        var settings = NeoYDeploymentSettings()
        settings.tunnelMode = .named
        settings.publicHostname = "my.neo.qili2.com"
        XCTAssertNil(settings.tunnelDNSHostname)
        XCTAssertEqual(settings.publicMCPURL, "https://my.neo.qili2.com/mcp")
        XCTAssertEqual(settings.configuredTunnelDNSHostname, "my.neo.qili2.com")
        let yaml = try NeoYTunnelRuntime.namedTunnelConfiguration(
            tunnelID: "fixture", credentials: "/tmp/fixture.json", settings: settings)
        XCTAssertTrue(yaml.contains("hostname: my.neo.qili2.com"))
        XCTAssertFalse(yaml.contains("neo-origin.qili2.com"))
        settings.tunnelDNSHostname = "neo-origin.qili2.com"
        XCTAssertThrowsError(try settings.validated())
        settings.tunnelDNSHostname = "https://evil.example"
        XCTAssertThrowsError(try settings.validated())
    }

    func testRetiredNeoHostnameCannotReturnThroughNamedSettingsOrTunnelIngress() throws {
        var settings = NeoYDeploymentSettings()
        settings.tunnelMode = .named
        settings.publicHostname = "neoy.qili2.com"
        XCTAssertThrowsError(try settings.validated())
        settings.publicHostname = "my.neo.qili2.com"
        settings.tunnelDNSHostname = "NEOY.QILI2.COM."
        XCTAssertThrowsError(try settings.validated())
        settings.tunnelDNSHostname = "neo-origin.qili2.com"
        XCTAssertThrowsError(try settings.validated())
        settings.tunnelDNSHostname = nil
        XCTAssertNoThrow(try settings.validated())
        let safe = try NeoYTunnelRuntime.namedTunnelConfiguration(
            tunnelID: "fixture", credentials: "/tmp/fixture.json", settings: settings)
        XCTAssertTrue(NeoYRetiredPublicHostname.matches("neo-origin.qili2.com"))
        XCTAssertTrue(NeoYRetiredPublicHostname.appearsAsTunnelIngress(
            safe.replacingOccurrences(of: "my.neo.qili2.com", with: "neo-origin.qili2.com")))
        XCTAssertFalse(NeoYRetiredPublicHostname.appearsAsTunnelIngress(safe))
        let stale = safe.replacingOccurrences(
            of: "  - service: http_status:404",
            with: "  - hostname: neoy.qili2.com\n    service: http://127.0.0.1:6767\n"
                + "  - service: http_status:404")
        XCTAssertTrue(NeoYRetiredPublicHostname.appearsAsTunnelIngress(stale))
        XCTAssertThrowsError(try NeoYTunnelRuntime.validateManagedConfiguration(stale, tunnelID: "fixture"))
        XCTAssertNoThrow(try NeoYTunnelRuntime.validateManagedConfiguration(safe, tunnelID: "fixture"))
        XCTAssertTrue(NeoYRetiredPublicHostname.matchesAudience("https://neoy.qili2.com/mcp"))
        XCTAssertFalse(NeoYRetiredPublicHostname.matchesAudience("https://my.neo.qili2.com/mcp"))
    }

    func testCleanUserNoAccountDefaultsToTemporaryTunnel() throws {
        let fresh = NeoYDeploymentSettings()
        XCTAssertEqual(fresh.tunnelMode, .off)
        XCTAssertNil(fresh.publicMCPURL)
        let enabled = try fresh.settingRemoteEnabled(true)
        XCTAssertEqual(enabled.tunnelMode, .quick)
        XCTAssertEqual(enabled.preferredTunnelMode, .quick)
        // Quick Tunnel URLs are stored by the live runtime, so don't read
        // the test host's real public-url file as part of a pure settings test.
        XCTAssertEqual(enabled.configuredAIConnectorName, "neo")
        let saved = try JSONDecoder().decode(NeoYDeploymentSettings.self, from: JSONEncoder().encode(enabled))
        XCTAssertEqual(saved.tunnelMode, .quick)
        XCTAssertEqual(saved.configuredTunnelDNSHostname, "")
    }

    func testOwnDomainUsesUsersHostnameNotNeoOwnersMCP() throws {
        let fresh = NeoYDeploymentSettings()
        XCTAssertThrowsError(try fresh.applyingRemoteAddress(.named, hostname: "", enabled: true))
        let named = try fresh.applyingRemoteAddress(.named, hostname: "alice.example.com", enabled: true)
        XCTAssertEqual(named.publicMCPURL, "https://alice.example.com/mcp")
        let yaml = try NeoYTunnelRuntime.namedTunnelConfiguration(
            tunnelID: "alice-tunnel", credentials: "/tmp/alice.json", settings: named)
        XCTAssertTrue(yaml.contains("hostname: alice.example.com"))
        XCTAssertFalse(yaml.contains("neo.qili2.com"))
    }

    func testAIConnectorNameDefaultsAndPersists() throws {
        let existing = try JSONEncoder().encode(NeoYDeploymentSettings())
        var oldFields = try XCTUnwrap(JSONSerialization.jsonObject(with: existing) as? [String: Any])
        oldFields.removeValue(forKey: "aiConnectorName")
        let olderJSON = try JSONSerialization.data(withJSONObject: oldFields)
        let old = try JSONDecoder().decode(NeoYDeploymentSettings.self, from: olderJSON)
        XCTAssertEqual(old.configuredAIConnectorName, "neo")
        var configured = old
        configured.aiConnectorName = "neo-new"
        XCTAssertNoThrow(try configured.validated())
        let decoded = try JSONDecoder().decode(NeoYDeploymentSettings.self, from: JSONEncoder().encode(configured))
        XCTAssertEqual(decoded.configuredAIConnectorName, "neo-new")
        configured.aiConnectorName = "Neo New!"
        XCTAssertThrowsError(try configured.validated())
    }

    func testNamedTunnelBootstrapsOnlyPrimaryHostAndVerifiesExistingConfig() throws {
        var settings = NeoYDeploymentSettings()
        settings.tunnelMode = .named
        settings.publicHostname = "my.neo.qili2.com"
        let initial = try NeoYTunnelRuntime.namedTunnelConfiguration(
            tunnelID: "test-tunnel", credentials: "/tmp/test.json", settings: settings)
        XCTAssertTrue(initial.contains("hostname: my.neo.qili2.com"))
        XCTAssertFalse(initial.contains("gpu.qili2.com"))
        XCTAssertTrue(initial.hasSuffix("  - service: http_status:404\n"))

        let ownerEditedYAML = initial.replacingOccurrences(
            of: "  - service: http_status:404",
            with: "  - hostname: models.qili2.com\n    service: http://127.0.0.1:8769\n"
                + "  - hostname: compute.qili2.com\n    service: http://127.0.0.1:8798\n"
                + "  - service: http_status:404")
        XCTAssertNoThrow(try NeoYTunnelRuntime.validateManagedConfiguration(
            ownerEditedYAML, tunnelID: "test-tunnel"))
        XCTAssertThrowsError(try NeoYTunnelRuntime.validateManagedConfiguration(
            ownerEditedYAML, tunnelID: "another-tunnel"))
    }

    func testRemoteProviderCommandEditsOnlyProviderExposure() throws {
        XCTAssertEqual(try NeoYSetupParser.parse("deployment provider enable chat-gateway"),
                       .deploymentProvider(name: "chat-gateway", enabled: true))
        XCTAssertEqual(try NeoYSetupParser.parse("deployment provider disable chat-gateway-staging"),
                       .deploymentProvider(name: "chat-gateway-staging", enabled: false))
        XCTAssertThrowsError(try NeoYSetupParser.parse("deployment provider enable ../secret"))
        XCTAssertThrowsError(try NeoYSetupParser.parse("deployment provider enable all providers"))

        var applied = NeoYDeploymentSettings()
        applied.tunnelMode = .named
        applied.publicHostname = "neoy.example.com"
        applied.remoteTools = ["status", "chatgpt_self"]
        applied.remoteProviders = ["markcut"]
        let unchanged = applied
        var providers = applied.enabledRemoteProviders
        providers.insert("chat-gateway")
        applied.remoteProviders = providers
        XCTAssertEqual(applied.enabledRemoteProviders, ["markcut", "chat-gateway"])
        XCTAssertEqual(applied.publicHostname, unchanged.publicHostname)
        XCTAssertEqual(applied.tunnelMode, unchanged.tunnelMode)
        XCTAssertEqual(applied.remoteTools, unchanged.remoteTools)
    }

    func testNamedRemoteFeatureURLsUseOneAppliedOrigin() throws {
        let named = try NeoYDeploymentSettings().applyingRemoteAddress(
            .named, hostname: "neoy.example.com", enabled: true)
        XCTAssertEqual(named.publicMCPURL, "https://neoy.example.com/mcp")
        XCTAssertEqual(named.publicVNCURL, "https://neoy.example.com/vnc")
        XCTAssertEqual(named.publicURL(path: "/family-tutor"), "https://neoy.example.com/family-tutor")
        XCTAssertNil(named.publicURL(path: "//untrusted.example.com"))
        XCTAssertNil(named.publicURL(path: "/../secrets"))
        XCTAssertNil(named.publicURL(path: "/mcp?token=unsafe"))
        XCTAssertNil(try named.settingRemoteEnabled(false).publicVNCURL)
    }

    func testAddressDraftHasNoEffectUntilApplied() throws {
        var live = NeoYDeploymentSettings()
        live.tunnelMode = .quick
        live.preferredTunnelMode = .quick
        let draft = NeoYTunnelMode.named
        XCTAssertEqual(live.tunnelMode, .quick)
        XCTAssertEqual(live.preferredTunnelMode, .quick)

        let applied = try live.applyingRemoteAddress(
            draft, hostname: "mcp.example.com", enabled: true)
        XCTAssertEqual(applied.tunnelMode, .named)
        XCTAssertEqual(applied.preferredTunnelMode, .named)
        XCTAssertEqual(applied.publicHostname, "mcp.example.com")
        XCTAssertEqual(live.tunnelMode, .quick)
        XCTAssertEqual(live.publicHostname, "")
    }

    func testInvalidOwnDomainFailsWithoutChangingExistingSettings() {
        var live = NeoYDeploymentSettings()
        live.tunnelMode = .quick
        XCTAssertThrowsError(try live.applyingRemoteAddress(
            .named, hostname: "", enabled: true))
        XCTAssertThrowsError(try live.applyingRemoteAddress(
            .named, hostname: "https://bad.example.com", enabled: true))
        XCTAssertEqual(live.tunnelMode, .quick)
        XCTAssertNil(live.preferredTunnelMode)
    }

    func testAppliedPreferencePersistsWhileRemoteIsDisabled() throws {
        let original = NeoYDeploymentSettings()
        let updated = try original.applyingRemoteAddress(
            .named, hostname: "mcp.example.com", enabled: false)
        XCTAssertEqual(updated.tunnelMode, .off)
        XCTAssertEqual(updated.preferredTunnelMode, .named)
        let data = try JSONEncoder().encode(updated)
        let decoded = try JSONDecoder().decode(NeoYDeploymentSettings.self, from: data)
        XCTAssertEqual(decoded.preferredTunnelMode, .named)
        XCTAssertEqual(decoded.tunnelMode, .off)
    }

    func testPendingDomainSurvivesRemoteOffOnWithoutBeingApplied() throws {
        let applied = try NeoYDeploymentSettings().applyingRemoteAddress(
            .quick, hostname: "", enabled: true)
        let pendingMode = NeoYTunnelMode.named
        let pendingHostname = "draft.example.com"

        let off = try applied.settingRemoteEnabled(false)
        let backOn = try off.settingRemoteEnabled(true)
        XCTAssertEqual(off.tunnelMode, .off)
        XCTAssertEqual(off.preferredTunnelMode, .quick)
        XCTAssertEqual(backOn.tunnelMode, .quick)
        XCTAssertEqual(backOn.preferredTunnelMode, .quick)
        XCTAssertEqual(backOn.publicHostname, "")
        XCTAssertEqual(pendingMode, .named)
        XCTAssertEqual(pendingHostname, "draft.example.com")

        let committed = try backOn.applyingRemoteAddress(
            pendingMode, hostname: pendingHostname, enabled: true)
        XCTAssertEqual(committed.tunnelMode, .named)
        XCTAssertEqual(committed.publicHostname, pendingHostname)
    }

    func testExposureEditDoesNotApplyPendingDomainOrMode() throws {
        let applied = try NeoYDeploymentSettings().applyingRemoteAddress(
            .quick, hostname: "", enabled: true)
        let pendingMode = NeoYTunnelMode.named
        let pendingHostname = "draft.example.com"

        let exposed = applied.settingRemoteExposure(
            tools: ["status", "computer"], providers: ["family-tutor"])
        XCTAssertEqual(exposed.tunnelMode, .quick)
        XCTAssertEqual(exposed.preferredTunnelMode, .quick)
        XCTAssertEqual(exposed.publicHostname, "")
        XCTAssertEqual(exposed.enabledRemoteTools, ["status", "computer"])
        XCTAssertEqual(exposed.enabledRemoteProviders, ["family-tutor"])

        let committed = try exposed.applyingRemoteAddress(
            pendingMode, hostname: pendingHostname, enabled: true)
        XCTAssertEqual(committed.tunnelMode, .named)
        XCTAssertEqual(committed.publicHostname, pendingHostname)
        XCTAssertEqual(committed.enabledRemoteTools, exposed.enabledRemoteTools)
    }

    func testLegacyNamedJSONOffOnKeepsOwnDomain() throws {
        // pre-refactor file has no preferredTunnelMode key.
        let json = #"""
        {"mcpPort":6767,"tunnelMode":"named","tunnelName":"legacy",
         "publicHostname":"mcp.example.com","remoteTools":["status"]}
        """#
        let legacy = try JSONDecoder().decode(
            NeoYDeploymentSettings.self, from: Data(json.utf8))
        XCTAssertNil(legacy.preferredTunnelMode)
        XCTAssertEqual(legacy.tunnelMode, .named)

        let off = try legacy.settingRemoteEnabled(false)
        XCTAssertEqual(off.tunnelMode, .off)
        XCTAssertEqual(off.preferredTunnelMode, .named)
        let persisted = try JSONDecoder().decode(NeoYDeploymentSettings.self,
            from: JSONEncoder().encode(off))
        let on = try persisted.settingRemoteEnabled(true)
        XCTAssertEqual(on.tunnelMode, .named)
        XCTAssertEqual(on.preferredTunnelMode, .named)
        XCTAssertEqual(on.publicHostname, "mcp.example.com")
    }

    func testLegacyQuickAndOffJSONKeepExpectedMode() throws {
        for mode in ["quick", "off"] {
            let json = """
            {"mcpPort":6767,"tunnelMode":"\(mode)","tunnelName":"",
             "publicHostname":"","preferredTunnelMode":null}
            """
            let legacy = try JSONDecoder().decode(
                NeoYDeploymentSettings.self, from: Data(json.utf8))
            let off = try legacy.settingRemoteEnabled(false)
            XCTAssertEqual(off.tunnelMode, .off)
            XCTAssertEqual(off.preferredTunnelMode, .quick)
            let on = try off.settingRemoteEnabled(true)
            XCTAssertEqual(on.tunnelMode, .quick)
            XCTAssertEqual(on.preferredTunnelMode, .quick)
        }
    }
    func testTemporaryConnectorIdentityChangesWithEndpoint() {
        var settings = NeoYDeploymentSettings()
        settings.aiConnectorName = "neo-home98"
        settings.tunnelMode = .quick
        let first = settings.effectiveAIConnectorName(endpoint: "https://first.trycloudflare.com/mcp")
        XCTAssertEqual(first,"neo-home98")
        XCTAssertEqual(first, settings.effectiveAIConnectorName(endpoint: "https://first.trycloudflare.com/mcp"))
        XCTAssertEqual(first, settings.effectiveAIConnectorName(endpoint: "https://second.trycloudflare.com/mcp"))
        settings.aiConnectorName = nil
        let defaultFirst=settings.effectiveAIConnectorName(endpoint: "https://first.trycloudflare.com/mcp")
        XCTAssertTrue(defaultFirst.hasPrefix("neo-"))
        XCTAssertNotEqual(defaultFirst,settings.effectiveAIConnectorName(endpoint: "https://second.trycloudflare.com/mcp"))
        settings.tunnelMode = .named
        settings.aiConnectorName = "neo-home98"
        XCTAssertEqual(settings.effectiveAIConnectorName(endpoint: "https://neo.example/mcp"), "neo-home98")
    }
}
