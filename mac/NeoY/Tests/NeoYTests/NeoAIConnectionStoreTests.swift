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
}
