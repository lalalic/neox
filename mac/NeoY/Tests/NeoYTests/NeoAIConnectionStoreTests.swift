import CryptoKit
import Foundation
import XCTest
@testable import NeoY

final class NeoAIConnectionStoreTests: XCTestCase {
    func testOnlyVerifiedToolProofPersistsAcrossFreshRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-ai-test-\(UUID())")
        let file = dir.appendingPathComponent("verification.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = "https://my-neo.example.com/mcp"
        XCTAssertFalse(NeoAIConnectionStore.isVerified("grok", endpoint: url, connectorName: "neo", at: file))
        try NeoAIConnectionStore.markVerified("grok", endpoint: url, connectorName: "neo", at: file)
        XCTAssertTrue(NeoAIConnectionStore.isVerified("grok", endpoint: url, connectorName: "neo", at: file))
        XCTAssertFalse(NeoAIConnectionStore.isVerified("claude", endpoint: url, connectorName: "neo", at: file))
        XCTAssertFalse(NeoAIConnectionStore.isVerified("grok", endpoint: "https://new-tunnel.example.com/mcp", connectorName: "neo", at: file))
        XCTAssertFalse(NeoAIConnectionStore.isVerified("grok", endpoint: url, connectorName: "other", at: file))
        try NeoAIConnectionStore.markVerified("claude", endpoint: url, connectorName: "neo", at: file)
        XCTAssertTrue(NeoAIConnectionStore.isVerified("claude", endpoint: url, connectorName: "neo", at: file))
        let persisted = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(persisted.contains("my-neo.example.com")) // Endpoint is fingerprinted.
        XCTAssertFalse(persisted.contains("waiting_user"))
        XCTAssertFalse(persisted.contains("probe_required"))
        XCTAssertFalse(persisted.contains("token"))
    }

    func testURLChangeRebindsRecordsButNeverClaimsSuccessWithoutNewToolCall() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-ai-url-change-\(UUID())")
        let file = dir.appendingPathComponent("verification.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let oldURL = "https://previous.trycloudflare.com/mcp"
        let newURL = "https://next.trycloudflare.com/mcp"
        try NeoAIConnectionStore.markVerified("grok", endpoint: oldURL, connectorName: "neo", at: file)
        try NeoAIConnectionStore.markVerified("claude", endpoint: oldURL, connectorName: "neo", at: file)
        XCTAssertTrue(NeoAIConnectionStore.isVerified("grok", endpoint: oldURL, connectorName: "neo", at: file))
        try NeoAIConnectionStore.rebind(to: newURL, connectorName: "neo", at: file)
        for provider in ["grok", "claude"] {
            XCTAssertFalse(NeoAIConnectionStore.isVerified(provider, endpoint: oldURL, connectorName: "neo", at: file))
            XCTAssertFalse(NeoAIConnectionStore.isVerified(provider, endpoint: newURL, connectorName: "neo", at: file))
        }
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains(oldURL))
        XCTAssertFalse(saved.contains(newURL))
        XCTAssertTrue(saved.contains("\"verified\":false"))
        // Successful proof from only Grok cannot turn Claude into 'verified'.
        try NeoAIConnectionStore.markVerified("grok", endpoint: newURL, connectorName: "neo", at: file)
        XCTAssertTrue(NeoAIConnectionStore.isVerified("grok", endpoint: newURL, connectorName: "neo", at: file))
        XCTAssertFalse(NeoAIConnectionStore.isVerified("claude", endpoint: newURL, connectorName: "neo", at: file))
        // An unchanged address must not reset valid proof.
        try NeoAIConnectionStore.rebind(to: newURL, connectorName: "neo", at: file)
        XCTAssertTrue(NeoAIConnectionStore.isVerified("grok", endpoint: newURL, connectorName: "neo", at: file))
        // A connector name change also requires re-verification.
        try NeoAIConnectionStore.rebind(to: newURL, connectorName: "neo-new", at: file)
        XCTAssertFalse(NeoAIConnectionStore.isVerified("grok", endpoint: newURL, connectorName: "neo-new", at: file))
    }

    func testAutoRecoveryRequiresPriorVerifiedProofAndClaimsOncePerURL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-auto-(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("connections.json")
        let old = "https://old.trycloudflare.com/mcp"
        let next = "https://new.trycloudflare.com/mcp"
        let later = "https://later.trycloudflare.com/mcp"
        try NeoAIConnectionStore.recordSetupState("claude", endpoint: old,
            connectorName: "neo", state: "authorization_required", at: file)
        try NeoAIConnectionStore.markVerified("chatgpt", endpoint: old, connectorName: "neo", at: file)
        try NeoAIConnectionStore.rebind(to: next, connectorName: "neo", at: file)
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: next, connectorName: "neo", at: file), ["chatgpt"])
        XCTAssertFalse(NeoAIConnectionStore.isVerified("chatgpt", endpoint: next,
            connectorName: "neo", at: file))
        XCTAssertTrue(try NeoAIConnectionStore.claimAutomaticRecovery("chatgpt",
            endpoint: next, connectorName: "neo", at: file))
        XCTAssertFalse(try NeoAIConnectionStore.claimAutomaticRecovery("chatgpt",
            endpoint: next, connectorName: "neo", at: file))
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: next, connectorName: "neo", at: file), [])
        try NeoAIConnectionStore.rebind(to: next, connectorName: "neo", at: file)
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: next, connectorName: "neo", at: file), [])
        // Repeated rotation permits one new attempt but no false proof.
        try NeoAIConnectionStore.rebind(to: later, connectorName: "neo", at: file)
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: later, connectorName: "neo", at: file), ["chatgpt"])
        XCTAssertTrue(try NeoAIConnectionStore.claimAutomaticRecovery("chatgpt",
            endpoint: later, connectorName: "neo", at: file))
        try NeoAIConnectionStore.markVerified("chatgpt", endpoint: later,
            connectorName: "neo", at: file)
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: later, connectorName: "neo", at: file), [])
        XCTAssertTrue(NeoAIConnectionStore.isVerified("chatgpt",
            endpoint: later, connectorName: "neo", at: file))
    }

    func testAutoRecoveryCannotCrossConnectorRename() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-auto-name-(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("connections.json")
        let original = "https://old.trycloudflare.com/mcp"
        let rotated = "https://new.trycloudflare.com/mcp"
        try NeoAIConnectionStore.markVerified("grok", endpoint: original,
            connectorName: "neo-home98", at: file)
        try NeoAIConnectionStore.rebind(to: rotated, connectorName: "neo-renamed", at: file)
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: rotated, connectorName: "neo-renamed", at: file), [])
        XCTAssertFalse(try NeoAIConnectionStore.claimAutomaticRecovery("grok",
            endpoint: rotated, connectorName: "neo-renamed", at: file))
        try NeoAIConnectionStore.rebind(to: "https://later.trycloudflare.com/mcp",
            connectorName: "neo-renamed", at: file)
        XCTAssertEqual(NeoAIConnectionStore.pendingAutomaticRecovery(
            endpoint: "https://later.trycloudflare.com/mcp", connectorName: "neo-renamed", at: file), [])
    }

    func testMigratesExistingVerifiedProofWithoutInventingNewProofs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-ai-legacy-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("verification.json")
        let url = "https://original.example.com/mcp"
        let digest = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        let old = "{\"version\":1,\"verified\":{\"claude\":{\"endpointFingerprint\":\"\(digest)\",\"connectorName\":\"neo\"}}}"
        try old.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(NeoAIConnectionStore.isVerified("claude", endpoint: url, connectorName: "neo", at: file))
        try NeoAIConnectionStore.rebind(to: "https://changed.example.com/mcp", connectorName: "neo", at: file)
        XCTAssertFalse(NeoAIConnectionStore.isVerified("claude", endpoint: url, connectorName: "neo", at: file))
        XCTAssertFalse(NeoAIConnectionStore.isVerified("claude", endpoint: "https://changed.example.com/mcp", connectorName: "neo", at: file))
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("\"version\":2"))
    }

    func testBadOrUnsupportedRecordsNeverBecomeVerifiedOrOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neo-ai-test-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("verification.json")
        try "{broken".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try NeoAIConnectionStore.markVerified("grok", endpoint: "https://neo.test/mcp", connectorName: "neo", at: file))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{broken")
        XCTAssertFalse(NeoAIConnectionStore.isVerified("grok", endpoint: "https://neo.test/mcp", connectorName: "neo", at: file))
    }

    func testUnsafeOrInvalidEndpointCannotBeRecorded() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("neo-ai-test-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try NeoAIConnectionStore.markVerified("../bad", endpoint: "https://neo.test/mcp", connectorName: "neo", at: file))
        XCTAssertThrowsError(try NeoAIConnectionStore.markVerified("grok", endpoint: "http://neo.test/mcp", connectorName: "neo", at: file))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testIncompleteSetupStageSurvivesReopenWithoutInventingMCPProof() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("neo-stage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let endpoint = "https://current.trycloudflare.com/mcp"
        let connector = "neo-home98"
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url), "not_verified")
        try NeoAIConnectionStore.recordSetupState("chatgpt", endpoint:endpoint,
            connectorName:connector, state:"authorization_required", at:url)
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url), "authorization_required")
        XCTAssertFalse(NeoAIConnectionStore.isVerified("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url))
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt",
            endpoint:"https://other.trycloudflare.com/mcp", connectorName:connector,
            at:url), "not_verified")
        XCTAssertThrowsError(try NeoAIConnectionStore.recordSetupState("chatgpt",
            endpoint:endpoint, connectorName:connector, state:"fake_connected", at:url))
        try NeoAIConnectionStore.rebind(to:"https://other.trycloudflare.com/mcp",
            connectorName:connector, at:url)
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url), "not_verified")
        try NeoAIConnectionStore.markVerified("chatgpt",
            endpoint:endpoint, connectorName:connector, at:url)
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url), "connected")
        try NeoAIConnectionStore.recordSetupState("chatgpt", endpoint:endpoint,
            connectorName:connector, state:"authorization_required", at:url)
        XCTAssertFalse(NeoAIConnectionStore.isVerified("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url))
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt", endpoint:endpoint,
            connectorName:connector, at:url), "authorization_required")
    }

    func testAutomaticTunnelProbeRetriesTransientDNSWithoutClaimingProvider() async throws {
        actor Recorder {
            private var count = 0
            func tryProbe() throws {
                count += 1
                if count < 3 { throw URLError(.cannotFindHost) }
            }
            var calls: Int { count }
        }
        let recorder = Recorder()
        try await NeoConnectAI.waitForPublicMCP("https://new.trycloudflare.com/mcp",
            attempts: 4, probe: { _ in try await recorder.tryProbe() },
            pause: {})
        let calls = await recorder.calls
        XCTAssertEqual(calls, 3)
        let failure = Recorder()
        var didThrow = false
        do {
            try await NeoConnectAI.waitForPublicMCP("https://new.trycloudflare.com/mcp",
                attempts: 2, probe: { _ in try await failure.tryProbe() },
                pause: {})
        } catch {
            didThrow = true
        }
        XCTAssertTrue(didThrow)
        let failureCalls = await failure.calls
        XCTAssertEqual(failureCalls, 2)
    }

    func testExistingVersionTwoProofFileRemainsReadable() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("neo-stage-old-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"version":2,"verified":{}}"#.utf8).write(to:file)
        let url = "https://neo.example.com/mcp"
        try NeoAIConnectionStore.recordSetupState("chatgpt", endpoint:url,
            connectorName:"neo", state:"permissions_required", at:file)
        XCTAssertEqual(NeoAIConnectionStore.displayState("chatgpt", endpoint:url,
            connectorName:"neo", at:file), "permissions_required")
    }
}
