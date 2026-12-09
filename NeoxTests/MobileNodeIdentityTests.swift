import CryptoKit
import Foundation
import XCTest
@testable import NeoxApp

final class MobileNodeIdentityTests: XCTestCase {
    private func fixture(key: P256.Signing.PrivateKey, nonce: String, url: String,
                         signedURL: String? = nil) throws -> MobileNodeIdentity {
        let publicKey = key.publicKey.x963Representation
        let signature = try key.signature(for: Data("neo-mobile-node-v1\n\(nonce)\n\(signedURL ?? url)".utf8))
        return MobileNodeIdentity(nodeId: SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined(),
                                  publicKey: publicKey.base64EncodedString(),
                                  remoteURL: url, challenge: nonce, signature: signature.derRepresentation.base64EncodedString())
    }

    func testSameNodeAcrossOriginsAndRejectsImpostor() throws {
        let key = P256.Signing.PrivateKey(), nonce = UUID().uuidString
        let first = try fixture(key: key, nonce: nonce, url: "https://first.example/mcp")
        try first.verify(challenge: nonce, pinnedID: nil)
        let second = try fixture(key: key, nonce: nonce, url: "https://second.example/mcp")
        try second.verify(challenge: nonce, pinnedID: first.nodeId)
        let impostor = try fixture(key: P256.Signing.PrivateKey(), nonce: nonce, url: second.remoteURL)
        XCTAssertThrowsError(try impostor.verify(challenge: nonce, pinnedID: first.nodeId))
    }

    func testRejectsReplayAndModifiedCanonicalURL() throws {
        let key = P256.Signing.PrivateKey(), nonce = UUID().uuidString
        let proof = try fixture(key: key, nonce: nonce, url: "https://first.example/mcp")
        XCTAssertThrowsError(try proof.verify(challenge: UUID().uuidString, pinnedID: proof.nodeId))
        let modified = try fixture(key: key, nonce: nonce, url: "https://wrong.example/mcp", signedURL: proof.remoteURL)
        XCTAssertThrowsError(try modified.verify(challenge: nonce, pinnedID: proof.nodeId))
    }
}
