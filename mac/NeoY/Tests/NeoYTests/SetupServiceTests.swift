import XCTest

@testable import NeoY

final class SetupServiceTests: XCTestCase {
    func testClusterRejectsUnsafeNodeNamesBeforeSSH() async throws {
        let store = NeoYNodeStore(file: Self.makeDirectory().appendingPathComponent("nodes.json"))
        let service = NeoYNodeService(store: store)
        for name in ["../escape", "_bad", "x<xml>", "x;whoami"] {
            do {
                _ = try await service.execute("add \(name) --ssh test@127.0.0.1")
                XCTFail("unsafe node name accepted: \(name)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("node name"),"\(error)")
            }
        }
    }

    func testAuthCallbackCommandsAreTyped() throws {
        let url = "https://example.app/oauth/callback"
        XCTAssertEqual(try NeoYSetupParser.parse("auth callback list"), .authCallbackList)
        XCTAssertEqual(try NeoYSetupParser.parse("auth callback add " + url), .authCallbackAdd(url))
        XCTAssertEqual(try NeoYSetupParser.parse("auth callback remove " + url), .authCallbackRemove(url))
        XCTAssertThrowsError(try NeoYSetupParser.parse("auth callback add"))
        XCTAssertThrowsError(try NeoYSetupParser.parse("auth callback replace " + url))
    }

    func testAuthCallbackSetupMutationsApplyToLiveOAuthAndPersist() async throws {
        let directory = Self.makeDirectory()
        try prepareOAuthFixtureConfig(directory)
        let store = NeoYFileControlPlaneStore(directory: directory)
        let setup = NeoYSetupService(
            makeStatus: { Self.makeStatus() },
            controlPlane: NeoYControlPlaneService(store: store),
            oauthRedirectDirectory: directory
        )
        let callback = "https://next-agent.example/oauth/return"
        func decode(_ reply: String) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        }
        let initial = try decode(await setup.execute(.authCallbackList))
        let defaults = try XCTUnwrap(initial["callbacks"] as? [String])
        XCTAssertTrue(defaults.contains("https://chatgpt.com/connector_platform_oauth_redirect"))
        XCTAssertEqual((initial["rules"] as? [[String: Any]])?.count, 8)
        XCTAssertEqual((initial["sources"] as? [String: String])?["chatgpt"], "builtin")
        let added = try decode(await setup.execute(.authCallbackAdd(callback)))
        XCTAssertEqual(added["callbacks"] as? [String], (defaults + [callback]).sorted())
        XCTAssertEqual((added["rules"] as? [[String: Any]])?.count, 9)
        XCTAssertEqual((added["sources"] as? [String: String])?["custom:" + callback], "custom")
        let oauth = NeoYOAuthService(clientID: "configured-client", consentToken: "test-token-for-tests",
                                     stateURL: directory.appendingPathComponent("native-oauth-state.json"))
        let body = try JSONSerialization.data(withJSONObject: [
            "client_name": "Future Connector", "redirect_uris": [callback],
            "token_endpoint_auth_method": "none",
        ])
        func register() -> Int? {
            oauth.handle(method: "POST", path: "/register", requestTarget: "/register",
                headers: ["host": "neoy.example", "x-forwarded-proto": "https"], body: body)?.status
        }
        XCTAssertEqual(register(), 201)
        let removed = try decode(await setup.execute(.authCallbackRemove(callback)))
        XCTAssertEqual(removed["callbacks"] as? [String], defaults)
        XCTAssertEqual(register(), 400)
        XCTAssertEqual(try NeoYOAuthRedirectStore(directory: directory).list(), defaults)
        let removedRule = try decode(await setup.execute(.authCallbackRemove("chatgpt-connector")))
        XCTAssertEqual((removedRule["rules"] as? [[String: Any]])?.count, 7)
        XCTAssertFalse(NeoYOAuthRedirectStore(directory: directory).allows("https://chatgpt.com/connector/oauth/a"))
    }

    func testRustOnlyCoreSetupCommands() throws {
        XCTAssertEqual(try NeoYSetupParser.parse("core status"), .coreStatus)
        XCTAssertEqual(try NeoYSetupParser.parse("core upgrade bundled"), .coreUpgrade("bundled"))
        XCTAssertEqual(try NeoYSetupParser.parse("core upgrade /tmp/signed-core"), .coreUpgrade("/tmp/signed-core"))
        XCTAssertEqual(try NeoYSetupParser.parse("core rollback"), .coreRollback)
        XCTAssertThrowsError(try NeoYSetupParser.parse("core provider node"))
        XCTAssertThrowsError(try NeoYSetupParser.parse("core provider rust"))
        XCTAssertEqual(try NeoYSetupParser.parse("help core"), .help(topic: .core))
        XCTAssertThrowsError(try NeoYSetupParser.parse("core upgrade"))
    }

    func testFilesSetupParsing() throws {
        XCTAssertEqual(try NeoYSetupParser.parse("files list"), .filesList)
        XCTAssertEqual(try NeoYSetupParser.parse("files mount vlog /tmp/vlog"), .filesMount(name: "vlog", path: "/tmp/vlog"))
        XCTAssertEqual(try NeoYSetupParser.parse("files unmount vlog"), .filesUnmount("vlog"))
        XCTAssertEqual(try NeoYSetupParser.parse("files url /tmp/vlog/video.md"), .filesURL("/tmp/vlog/video.md"))
        XCTAssertEqual(try NeoYSetupParser.parse("help files"), .help(topic: .files))
    }

    func testTunnelNameIsStableAndHostnameScoped() {
        XCTAssertEqual(
            NeoYTunnelRuntime.defaultTunnelName(hostname: "NeoY.Example.com"),
            NeoYTunnelRuntime.defaultTunnelName(hostname: "neoy.example.com")
        )
        XCTAssertTrue(NeoYTunnelRuntime.defaultTunnelName(hostname: "neoy.example.com").hasPrefix("neoy-neoy-example-com-"))
        XCTAssertNotEqual(
            NeoYTunnelRuntime.defaultTunnelName(hostname: "neoy.example.com"),
            NeoYTunnelRuntime.defaultTunnelName(hostname: "other.example.com")
        )
    }

    func testParserAcceptsAliasAndStatus() throws {
        XCTAssertEqual(try NeoYSetupParser.parse("neoy.setup status"), .status)
        XCTAssertEqual(try NeoYSetupParser.parse("setup"), .help(topic: nil))
        XCTAssertEqual(try NeoYSetupParser.parse(" setup  "), .help(topic: nil))
        XCTAssertEqual(try NeoYSetupParser.parse("help"), .help(topic: nil))
    }

    func testParserDefaultsToOverviewHelpAndResolvesTopics() throws {
        XCTAssertEqual(try NeoYSetupParser.parse(nil), .help(topic: nil))
        XCTAssertEqual(try NeoYSetupParser.parse("help overview"), .help(topic: .overview))
        XCTAssertEqual(try NeoYSetupParser.parse("neoy.setup help \"roadmap\""), .help(topic: .roadmap))
    }

    func testParserRejectsUnknownCommandAndTopic() {
        XCTAssertThrowsError(try NeoYSetupParser.parse("startup add")) { error in
            XCTAssertEqual(error.localizedDescription, "unknown command 'startup'; run 'help'")
        }
        XCTAssertThrowsError(try NeoYSetupParser.parse("help bogus")) { error in
            XCTAssertTrue(error.localizedDescription.contains("unknown topic 'bogus'"))
        }
    }

    func testParserAcceptsTypedControlPlaneCommands() throws {
        XCTAssertEqual(try NeoYSetupParser.parse("config show"), .configuration)
        XCTAssertEqual(try NeoYSetupParser.parse("diagnostics enable"), .diagnosticsEnable)
        XCTAssertEqual(try NeoYSetupParser.parse("diagnostics disable"), .diagnosticsDisable)
        XCTAssertEqual(
            try NeoYSetupParser.parse("diagnostics set level warning"),
            .diagnosticsSet(.level(.warning))
        )
        XCTAssertEqual(
            try NeoYSetupParser.parse("diagnostics set retention-days 14"),
            .diagnosticsSet(.retentionDays(14))
        )
    }

    func testParserAcceptsFederationAndEventCommands() throws {
        XCTAssertEqual(
            try NeoYSetupParser.parse("mcp add events stdio:///opt/homebrew/bin/node?arg=%2Ftmp%2Fevents.mjs"),
            .mcpAdd(name: "events", url: "stdio:///opt/homebrew/bin/node?arg=%2Ftmp%2Fevents.mjs")
        )
        XCTAssertEqual(
            try NeoYSetupParser.parse("events notify blocked \"Need approval\" human action required"),
            .eventNotify(kind: .blocked, title: "Need approval", body: "human action required")
        )
        XCTAssertEqual(try NeoYSetupParser.parse("permissions status"), .permissionsStatus)
    }

    func testParserAcceptsFeatureLifecycleCommands() throws {
        XCTAssertEqual(try NeoYSetupParser.parse("feature list"), .featureList)
        XCTAssertEqual(try NeoYSetupParser.parse("features status family-tutor"), .featureStatus("family-tutor"))
        XCTAssertEqual(try NeoYSetupParser.parse("feature install family-tutor"), .featureInstall("family-tutor"))
        XCTAssertEqual(try NeoYSetupParser.parse("feature disable family-tutor"), .featureEnable("family-tutor", enabled: false))
        XCTAssertEqual(try NeoYSetupParser.parse("feature configure family-tutor '{\"children\":[{\"id\":\"sammy\",\"name\":\"Sammy\"}]}'"), .featureConfigure(id: "family-tutor", patchJSON: "{\"children\":[{\"id\":\"sammy\",\"name\":\"Sammy\"}]}"))
        XCTAssertEqual(try NeoYSetupParser.parse("feature doctor family-tutor"), .featureAction(id: "family-tutor", action: "doctor"))
        XCTAssertEqual(try NeoYSetupParser.parse("feature setup family-tutor"), .featureSetup("family-tutor"))
        XCTAssertEqual(try NeoYSetupParser.parse("feature complete family-tutor"), .featureComplete("family-tutor"))
        XCTAssertEqual(try NeoYSetupParser.parse("help features"), .help(topic: .features))
    }

    func testV1ControlPlaneMigratesToV3WithoutLosingDiagnostics() throws {
        let directory = Self.makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = """
        {"schemaVersion":1,"configuration":{"diagnostics":{"isEnabled":true,"level":"warning","retentionDays":21}}}
        """
        try Data(legacy.utf8).write(to: directory.appendingPathComponent("control-plane.json"))

        let outcome = try NeoYFileControlPlaneStore(directory: directory).loadOrCreate()

        XCTAssertEqual(outcome.document.schemaVersion, 3)
        XCTAssertTrue(outcome.document.configuration.diagnostics.isEnabled)
        XCTAssertEqual(outcome.document.configuration.diagnostics.level, .warning)
        XCTAssertEqual(outcome.document.configuration.diagnostics.retentionDays, 21)
        XCTAssertEqual(outcome.document.configuration.mcpServers, [])
    }

    func testConfigurationPersistsFederationAndEventPolicy() async throws {
        let store = NeoYFileControlPlaneStore(directory: Self.makeDirectory())
        let control = NeoYControlPlaneService(store: store)

        _ = try await control.upsertMCP(.init(name: "local", url: "http://127.0.0.1:9999/mcp"))
        _ = try await control.setEvent(.completed, enabled: false)

        let persisted = try store.loadOrCreate().document.configuration
        XCTAssertEqual(persisted.mcpServers.first?.name, "local")
        XCTAssertFalse(persisted.events.completed)
    }



    func testV2ControlPlaneMigratesToV3WithCapabilitiesEnabledByDefault() throws {
        let directory = Self.makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = """
        {"schemaVersion":2,"configuration":{"diagnostics":{"isEnabled":true,"level":"info","retentionDays":14},"startupServices":[{"name":"old","executable":"/bin/echo","arguments":["legacy"],"environment":{},"isEnabled":true,"restartPolicy":"never"}],"mcpServers":[],"events":{"blocked":true,"failure":true,"completed":true}}}
        """
        try Data(legacy.utf8).write(to: directory.appendingPathComponent("control-plane.json"))

        let outcome = try NeoYFileControlPlaneStore(directory: directory).loadOrCreate()

        XCTAssertEqual(outcome.document.schemaVersion, 3)
        XCTAssertTrue(NeoYOptionalCapability.allCases.allSatisfy {
            outcome.document.configuration.capabilities.isEnabled($0)
        })
    }

    func testCapabilityParserAndPersistence() async throws {
        XCTAssertEqual(
            try NeoYSetupParser.parse("capability disable demo-recording"),
            .capabilitySet(.demoRecording, enabled: false)
        )
        XCTAssertEqual(try NeoYSetupParser.parse("help capabilities"), .help(topic: .capabilities))

        let store = NeoYFileControlPlaneStore(directory: Self.makeDirectory())
        let setup = NeoYSetupService(
            makeStatus: { Self.makeStatus() },
            controlPlane: NeoYControlPlaneService(store: store)
        )
        _ = await setup.execute(.capabilitySet(.demoRecording, enabled: false))
        XCTAssertFalse(try store.loadOrCreate().document.configuration.capabilities.isEnabled(.demoRecording))
    }

    func testNativeCapabilitiesExposeOneFacadeAndDiscoverExactSchemas() async throws {
        XCTAssertEqual(AccessibilityTools.tools().map(\.name), ["computer"])
        XCTAssertEqual(DemoRecorderTools.tools().map(\.name), ["demo"])
        XCTAssertEqual(CaptureTourTools.tools().map(\.name), ["tour"])

        let computer = try XCTUnwrap(AccessibilityTools.tools().first)
        let help = try await computer.handler(.object([
            "command": .string("help"),
            "args": .object(["command": .string("get_app_state")]),
        ]))
        let data = try XCTUnwrap(help.data(using: .utf8))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let schema = try XCTUnwrap(object["schema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["app"])
    }

    func testCanonicalCoreToolSetIsSmallAndStable() {
        XCTAssertEqual(NeoYCoreRuntime.toolNames, [
            "setup", "cluster", "status", "shell", "fs", "content", "apply_file_patch",
            "codex", "terminal", "chatgpt_self"
        ])
        XCTAssertFalse(NeoYCoreRuntime.toolNames.contains("bridge_status"))
        XCTAssertFalse(NeoYCoreRuntime.toolNames.contains("shell_exec"))
        XCTAssertFalse(NeoYCoreRuntime.toolNames.contains("pty_start"))
    }

    func testTypedContentRequiresSeparateRemoteOptInAndExistingFilesystemAccess() {
        let catalog = NeoYControlPlaneConfiguration()
        XCTAssertTrue(NeoYRemoteToolCatalog.availableToolNames(configuration: catalog).contains("content"))
        XCTAssertFalse(NeoYRemoteToolCatalog.legacyAllRemoteToolNames(configuration: catalog).contains("content"))
        XCTAssertFalse(NeoYRemoteToolCatalog.migrateLegacyFeatures(["files"]).contains("content"))
        let providers: Set<String> = ["core", "other"]
        let ownership = ["content": "core", "mcp.other": "other"]
        func allowed(_ name: String, tools: Set<String>) -> Bool {
            MCPServer.remoteToolAllowed(name, tools: tools, providers: providers, ownership: ownership)
        }
        XCTAssertFalse(allowed("content", tools: []))
        XCTAssertFalse(allowed("content", tools: ["fs"]))
        XCTAssertFalse(allowed("content", tools: ["content"]))
        XCTAssertTrue(allowed("content", tools: ["content", "fs"]))
        XCTAssertTrue(allowed("fs", tools: ["fs"]))
        XCTAssertTrue(allowed("mcp.other", tools: []))
    }

    func testNeoVersionComesFromBundleVersionMetadata() {
        XCTAssertEqual(
            NeoYCoreRuntime.version(in: ["CFBundleShortVersionString": "2.3.4", "CFBundleVersion": "234"]),
            "2.3.4"
        )
        XCTAssertEqual(NeoYCoreRuntime.version(in: ["CFBundleVersion": "234"]), "234")
        XCTAssertEqual(NeoYCoreRuntime.version(in: [:]), "Unknown")
    }

    func testParserValidatesDiagnosticsSettings() {
        XCTAssertThrowsError(try NeoYSetupParser.parse("diagnostics set retention-days 0")) { error in
            XCTAssertEqual(error.localizedDescription, "retention-days must be an integer from 1 through 365; got 0")
        }
        XCTAssertThrowsError(try NeoYSetupParser.parse("diagnostics set level verbose")) { error in
            XCTAssertEqual(error.localizedDescription, "level must be one of info, warning, error; got 'verbose'")
        }
        XCTAssertThrowsError(try NeoYSetupParser.parse("diagnostics set filename test")) { error in
            XCTAssertEqual(
                error.localizedDescription,
                "unknown diagnostics property 'filename'; supported properties: level, retention-days"
            )
        }
    }

    func testSetupServiceReturnsTypedStatusWithControlPlaneHealth() async throws {
        let service = NeoYSetupService(makeStatus: { Self.makeStatus() }, controlPlane: Self.makeControlPlane())

        let result = await service.execute(.status)
        let data = try XCTUnwrap(result.data(using: .utf8))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["state"] as? String, "ready")
        XCTAssertEqual(object["bundle_identifier"] as? String, "com.neox.neoy.tests")
        XCTAssertEqual((object["mcp"] as? [String: Any])?["is_running"] as? Bool, true)
        XCTAssertEqual((object["neo_x_pairing"] as? [String: Any])?["is_selected"] as? Bool, false)
        let controlPlane = try XCTUnwrap(object["control_plane"] as? [String: Any])
        XCTAssertEqual(controlPlane["state"] as? String, "ready")
    }

    func testControlPlaneConfigurationRoundTrip() throws {
        let store = NeoYFileControlPlaneStore(directory: Self.makeDirectory())

        var loaded = try store.loadOrCreate()
        loaded.document.configuration.diagnostics.isEnabled = true
        loaded.document.configuration.diagnostics.level = .warning
        loaded.document.configuration.diagnostics.retentionDays = 30
        try store.save(loaded.document)

        let reloaded = try store.loadOrCreate()
        XCTAssertEqual(reloaded.document, loaded.document)
        XCTAssertEqual(reloaded.health.state, .ready)
    }

    func testMalformedConfigurationIsPreservedAndReplaced() throws {
        let directory = Self.makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"configuration\":".utf8).write(to: directory.appendingPathComponent("control-plane.json"))

        let outcome = try NeoYFileControlPlaneStore(directory: directory).loadOrCreate()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)

        XCTAssertEqual(outcome.document, NeoYControlPlaneDocument())
        XCTAssertEqual(outcome.health.state, .degraded)
        XCTAssertEqual(outcome.health.errorCode, "malformed_configuration")
        XCTAssertEqual(files.filter { $0.hasPrefix("control-plane-invalid-") }.count, 1)
    }

    func testUnsupportedSchemaIsReportedWithoutClaimingCurrentVersion() throws {
        let directory = Self.makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"schemaVersion\":2}".utf8).write(to: directory.appendingPathComponent("control-plane.json"))

        let outcome = try NeoYFileControlPlaneStore(directory: directory).loadOrCreate()

        XCTAssertEqual(outcome.document.schemaVersion, NeoYControlPlaneSchema.currentVersion)
        XCTAssertEqual(outcome.health.schemaVersion, 2)
        XCTAssertEqual(outcome.health.state, .degraded)
        XCTAssertEqual(outcome.health.errorCode, "malformed_configuration")
    }

    func testSetupCommandPersistsTypedConfiguration() async throws {
        let store = NeoYFileControlPlaneStore(directory: Self.makeDirectory())
        let setup = NeoYSetupService(
            makeStatus: { Self.makeStatus() },
            controlPlane: NeoYControlPlaneService(store: store)
        )

        let result = await setup.execute(.diagnosticsSet(.retentionDays(30)))
        let decoded = try Self.decodeMutationResult(result)

        XCTAssertTrue(decoded.ok)
        XCTAssertEqual(decoded.operation, "diagnostics.set")
        XCTAssertEqual(decoded.configuration.diagnostics.retentionDays, 30)
        XCTAssertEqual(try store.loadOrCreate().document.configuration.diagnostics.retentionDays, 30)
    }

    func testSetupCommandReportsSaveFailureAndDegradedHealth() async throws {
        let setup = NeoYSetupService(
            makeStatus: { Self.makeStatus() },
            controlPlane: NeoYControlPlaneService(store: FailingNeoYControlPlaneStore())
        )

        let result = await setup.execute(.diagnosticsEnable)
        let decoded = try Self.decodeMutationResult(result)

        XCTAssertFalse(decoded.ok)
        XCTAssertEqual(decoded.operation, "diagnostics.enable")
        XCTAssertEqual(decoded.error, "configuration state could not be saved: injected storage failure")
        XCTAssertEqual(decoded.controlPlane.state, .degraded)
        XCTAssertEqual(decoded.controlPlane.errorCode, "configuration_save_failed")
    }

    func testClusterIsCanonicalNodeToolName() {
        let service = NeoYNodeService()
        let names = NeoYNodeTools.tools(service: service).map(\.name)
        XCTAssertEqual(names, ["cluster"])
        XCTAssertFalse(names.contains("node"))
    }

    func testSSHAddressDefaultsPortTo22() throws {
        XCTAssertEqual(
            try NeoYSSHAddress.parse("chengli@home98"),
            NeoYSSHAddress(user: "chengli", host: "home98", port: 22)
        )
        XCTAssertEqual(
            try NeoYSSHAddress.parse("chengli@127.0.0.1#port=22022"),
            NeoYSSHAddress(user: "chengli", host: "127.0.0.1", port: 22022)
        )
    }

    func testReverseSSHProcessParsing() {
        let line = "/usr/bin/ssh -N -o BatchMode=yes -p 2222 -i /Users/lir/.ssh/id_ed25519 -R 127.0.0.1:22022:127.0.0.1:22 chengli@neo.example"
        XCTAssertEqual(
            NeoYSSHBootstrap.parseReverseSSH(from: line),
            .init(target: "chengli@neo.example", port: 2222, identityFile: "/Users/lir/.ssh/id_ed25519")
        )
    }

    func testRemovedAndRenamedRemoteToolsAreMigrated() {
        XCTAssertEqual(
            NeoYRemoteToolCatalog.normalizeToolNames(["apply_patch", "audit_tail", "ask_questions.submit", "ask_questions.cancel", "shell"]),
            Set(["apply_file_patch", "shell"])
        )
        XCTAssertEqual(
            NeoYRemoteToolCatalog.normalizeToolNames(["git_apply_patch", "shell"]),
            Set(["apply_file_patch", "shell"])
        )
        XCTAssertEqual(NeoYRemoteToolCatalog.normalizeToolNames(["chatgpt", "shell"]), ["chatgpt_self", "shell"])
        XCTAssertFalse(NeoYRemoteToolCatalog.coreToolNames.contains("chatgpt"))
        XCTAssertFalse(NeoYRemoteToolCatalog.coreToolNames.contains("audit_tail"))
        XCTAssertFalse(NeoYRemoteToolCatalog.coreToolNames.contains("apply_patch"))
    }

    func testRemoteFeatureClassification() {
        XCTAssertEqual(
            NeoYRemoteToolCatalog.migrateLegacyFeatures(["terminal", "files", "nodes"]),
            Set(["status", "shell", "terminal", "fs", "apply_file_patch", "cluster"])
        )
        let names = Set(NeoYRemoteToolCatalog.availableToolNames(configuration: NeoYControlPlaneConfiguration()))
        XCTAssertTrue(names.isSuperset(of: ["setup", "cluster", "status", "shell", "fs", "apply_file_patch", "codex", "terminal", "chatgpt_self"]))
        XCTAssertTrue(names.contains("computer"))
        XCTAssertFalse(names.contains("voice.reply"), "Retired voice tool must never be advertised")
        XCTAssertFalse(NeoYRemoteToolCatalog.visibleFeatureTools(
            discovered: ["voice.reply", "computer"],
            disabled: ["voice.reply", "voice.session"]).contains("voice.reply"))
        XCTAssertFalse(NeoYRemoteToolCatalog.remoteTools(for: ["status", "voice.reply"]).contains("voice.reply"))
        XCTAssertFalse(NeoYRemoteToolCatalog.migrateLegacyFeatures(["voice.reply"]).contains("voice.reply"))
    }

    func testV3LegacyStartupServicesAreNormalizedAway() throws {
        let directory = Self.makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = """
        {"schemaVersion":3,"configuration":{"diagnostics":{"isEnabled":false,"level":"info","retentionDays":7},"startupServices":[{"name":"old","executable":"/bin/echo"}],"mcpServers":[],"events":{"blocked":true,"failure":true,"completed":true},"capabilities":{"disabled":[]}}}
        """
        let url = directory.appendingPathComponent("control-plane.json")
        try Data(legacy.utf8).write(to: url)

        _ = try NeoYFileControlPlaneStore(directory: directory).loadOrCreate()

        let normalized = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(normalized.contains("startupServices"))
    }

    func testV3LegacyMacBridgeIsNormalizedOutOfUserFederation() throws {
        let directory = Self.makeDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = """
        {"schemaVersion":3,"configuration":{"diagnostics":{"isEnabled":false,"level":"info","retentionDays":7},"mcpServers":[{"name":"macbridge","url":"stdio:///tmp/bridge.mjs","isEnabled":true},{"name":"events","url":"http://127.0.0.1:9999/mcp","isEnabled":true}],"events":{"blocked":true,"failure":true,"completed":true},"capabilities":{"disabled":[]}}}
        """
        let url = directory.appendingPathComponent("control-plane.json")
        try Data(legacy.utf8).write(to: url)

        let outcome = try NeoYFileControlPlaneStore(directory: directory).loadOrCreate()

        XCTAssertEqual(outcome.document.configuration.mcpServers.map(\.name), ["events"])
        let normalized = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(normalized.contains("\"name\" : \"macbridge\""))
    }

    func testMissingRustCoreDoesNotHideOtherFederatedProviders() throws {
        let absent = Self.makeDirectory().appendingPathComponent("missing-rust-core")
        let external = NeoYMCPServerConfiguration(name: "events", url: "http://127.0.0.1:9999/mcp", isEnabled: true)
        let legacy = NeoYMCPServerConfiguration(name: "macbridge", url: "stdio:///tmp/legacy", isEnabled: true)
        let resolved = NeoYBundledRuntime.resolvedMCPServers(userServers: [external, legacy], binary: absent)
        XCTAssertEqual(resolved.map(\.name), ["events"])
        XCTAssertEqual(resolved.first?.url, external.url)
        XCTAssertTrue(NeoYBundledRuntime.coreMCPServers(binary: absent).isEmpty)
    }

    func testBundledCoreToolsAreFlat() {
        XCTAssertEqual(NeoYBundledRuntime.exposedToolName(provider: "core", tool: "terminal"), "terminal")
        XCTAssertEqual(NeoYBundledRuntime.exposedToolName(provider: "core", tool: "apply_file_patch"), "apply_file_patch")
        XCTAssertNil(NeoYBundledRuntime.exposedToolName(provider: "macbridge", tool: "chrome_click"))
        XCTAssertNil(NeoYBundledRuntime.exposedToolName(provider: "macbridge", tool: "chatgpt_conversation_start"))
        XCTAssertEqual(NeoYBundledRuntime.exposedToolName(provider: "events", tool: "health"), "events")
        XCTAssertEqual(NeoYBundledRuntime.exposedToolName(provider: "family-tutor", tool: "reply"), "mcp.family-tutor")
    }

    func testChildProcessEnvironmentAddsGlobalCLIPathsWithoutDuplicates() {
        let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
        let environment = NeoYProcessEnvironment.childEnvironment(
            base: ["PATH": "/usr/bin:/opt/homebrew/bin"],
            homeDirectory: home
        )
        let path = environment["PATH"]?.split(separator: ":").map(String.init) ?? []

        XCTAssertEqual(path.first, "/usr/bin")
        XCTAssertEqual(path.filter { $0 == "/opt/homebrew/bin" }.count, 1)
        XCTAssertTrue(path.contains("/usr/local/bin"))
        XCTAssertTrue(path.contains("/Users/tester/.local/bin"))
    }

    func testChildProcessEnvironmentProvidesSystemFallbackPath() {
        let environment = NeoYProcessEnvironment.childEnvironment(base: [:], homeDirectory: URL(fileURLWithPath: "/Users/tester"))
        XCTAssertTrue(environment["PATH"]?.contains("/usr/bin") == true)
    }

    func testChildProcessEnvironmentDropsLegacyMacBridgeVariables() {
        let environment = NeoYProcessEnvironment.childEnvironment(
            base: [
                "PATH": "/usr/bin",
                "MAC_DEV_BRIDGE_DATA_DIR": "/tmp/legacy",
                "MAC_DEV_BRIDGE_UNLOCK_FILE": "/tmp/legacy/unlock",
                "NEO_CORE_DATA_DIR": "/tmp/neoy",
                "NEO_CORE_FULL_ACCESS_ACK": "I_UNDERSTAND_THIS_GRANTS_FULL_ACCESS",
            ],
            homeDirectory: URL(fileURLWithPath: "/Users/tester")
        )

        XCTAssertNil(environment["MAC_DEV_BRIDGE_DATA_DIR"])
        XCTAssertNil(environment["MAC_DEV_BRIDGE_UNLOCK_FILE"])
        XCTAssertEqual(environment["NEO_CORE_DATA_DIR"], "/tmp/neoy")
        XCTAssertNil(environment["NEO_CORE_FULL_ACCESS_ACK"])
    }

    func testBundledCoreEnvironmentUsesNeoYOwnedPaths() {
        XCTAssertEqual(NeoYBundledRuntime.coreEnvironment["NEO_CORE_DATA_DIR"], NeoYPaths.supportDirectory.appendingPathComponent("core").path)
        XCTAssertEqual(NeoYBundledRuntime.coreEnvironment["NEO_CORE_LOG_DIR"], NeoYPaths.logsDirectory.path)
        XCTAssertFalse(NeoYBundledRuntime.coreEnvironment.keys.contains { $0.hasPrefix("MAC_DEV_BRIDGE_") })
        XCTAssertEqual(NeoYBundledRuntime.coreEnvironment["NEO_CORE_FULL_ACCESS_ACK"], "I_UNDERSTAND_THIS_GRANTS_FULL_ACCESS")
        // Only the individually signed Rust seed in the app bundle can
        // recover a missing Core; no developer checkout or Node fallback.
        let packaged = NeoYManagedRustCoreRuntime.packaged
        let expected = (Bundle.main.resourceURL ?? Bundle.main.bundleURL)
            .appendingPathComponent("neoy-core-rust")
        XCTAssertEqual(packaged.standardizedFileURL, expected.standardizedFileURL)
    }

    private static func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("neoy-control-plane-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private static func makeControlPlane() -> NeoYControlPlaneService {
        NeoYControlPlaneService(store: MemoryNeoYControlPlaneStore())
    }

    private static func makeStatus() -> NeoYRuntimeStatus {
        NeoYRuntimeStatus(
            state: .ready,
            version: "test",
            bundleIdentifier: "com.neox.neoy.tests",
            startupMode: "test",
            mcp: NeoYRuntimeEndpoint(name: "MCP", url: "http://127.0.0.1:6767/mcp", isRunning: true, error: nil),
            neoXPairing: .unavailable,
            handoff: NeoYRuntimeEndpoint(name: "Handoff", url: "http://127.0.0.1:6767/agent", isRunning: true, error: nil),
            capabilities: ["test"],
            controlPlane: nil
        )
    }

    private static func decodeMutationResult(_ result: String) throws -> NeoYConfigurationMutationResult {
        let data = try XCTUnwrap(result.data(using: .utf8))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(NeoYConfigurationMutationResult.self, from: data)
    }
}

private struct MemoryNeoYControlPlaneStore: NeoYControlPlaneStoring {
    func loadOrCreate() throws -> NeoYControlPlaneLoadOutcome {
        NeoYControlPlaneLoadOutcome()
    }

    func save(_ document: NeoYControlPlaneDocument) throws {
        try document.validate()
    }
}

private struct FailingNeoYControlPlaneStore: NeoYControlPlaneStoring {
    func loadOrCreate() throws -> NeoYControlPlaneLoadOutcome {
        NeoYControlPlaneLoadOutcome()
    }

    func save(_ document: NeoYControlPlaneDocument) throws {
        throw NeoYControlPlaneError.saveFailed("injected storage failure")
    }
}
