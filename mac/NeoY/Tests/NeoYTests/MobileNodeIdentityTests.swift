import CryptoKit
import Foundation
import XCTest
@testable import NeoY

final class MobileNodeIdentityTests: XCTestCase {
    func testInstallationKeyPersistsAndSignsCanonicalURL() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("identity.key")
        let first = try NeoMobileNodeIdentity.loadKey(at: file)
        let second = try NeoMobileNodeIdentity.loadKey(at: file)
        XCTAssertEqual(first.publicKey.x963Representation, second.publicKey.x963Representation)
        let nonce = UUID().uuidString, url = "https://new.example/mcp"
        let proof = try NeoMobileNodeIdentity.proof(challenge: nonce, canonicalURL: url, key: second)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: proof) as? [String: String])
        let signature = try P256.Signing.ECDSASignature(derRepresentation: XCTUnwrap(Data(base64Encoded: body["signature"] ?? "")))
        XCTAssertEqual(body["nodeId"], NeoMobileNodeIdentity.id(for: first.publicKey))
        XCTAssertTrue(first.publicKey.isValidSignature(signature, for: Data("neo-mobile-node-v1\n\(nonce)\n\(url)".utf8)))
        XCTAssertFalse(first.publicKey.isValidSignature(signature, for: Data("neo-mobile-node-v1\n\(nonce)\nhttps://wrong.example/mcp".utf8)))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))
    }
}
