import XCTest
@testable import NeoxApp

final class MacScreenCredentialsTests: XCTestCase {
    func testSecureCredentialsCanBeSavedReadAndRemoved() throws {
        let endpoint = "https://example.invalid/mcp"
        defer { MacScreenCredentials.delete(for: endpoint) }
        try MacScreenCredentials.save(username: "test-user", password: "test-secret", for: endpoint)
        let saved = try XCTUnwrap(MacScreenCredentials.load(for: endpoint))
        XCTAssertEqual(saved.username, "test-user")
        XCTAssertEqual(saved.password, "test-secret")
        MacScreenCredentials.delete(for: endpoint)
        XCTAssertNil(MacScreenCredentials.load(for: endpoint))
    }
    func testCredentialReplacementDoesNotAffectAnotherMac() throws {
        let first = "https://desktop-a.example.invalid/mcp"
        let second = "https://desktop-b.example.invalid/mcp"
        defer { MacScreenCredentials.delete(for: first); MacScreenCredentials.delete(for: second) }
        try MacScreenCredentials.save(username: "a", password: "first", for: first)
        try MacScreenCredentials.save(username: "b", password: "second", for: second)
        try MacScreenCredentials.save(username: "a", password: "updated", for: first)
        XCTAssertEqual(MacScreenCredentials.load(for: first)?.password, "updated")
        XCTAssertEqual(MacScreenCredentials.load(for: second)?.password, "second")
    }
}
