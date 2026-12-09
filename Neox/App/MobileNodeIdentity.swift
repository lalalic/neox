import CryptoKit
import Foundation

struct MobileNodeIdentity: Decodable {
    let nodeId: String
    let publicKey: String
    let remoteURL: String
    let challenge: String
    let signature: String

    func verify(challenge expected: String, pinnedID: String?) throws {
        guard challenge == expected, UUID(uuidString: expected) != nil,
              let keyBytes = Data(base64Encoded: publicKey),
              let signatureBytes = Data(base64Encoded: signature),
              let key = try? P256.Signing.PublicKey(x963Representation: keyBytes),
              let signed = try? P256.Signing.ECDSASignature(derRepresentation: signatureBytes),
              SHA256.hash(data: keyBytes).map({ String(format: "%02x", $0) }).joined() == nodeId,
              pinnedID == nil || pinnedID == nodeId,
              key.isValidSignature(signed, for: Data("neo-mobile-node-v1\n\(challenge)\n\(remoteURL)".utf8))
        else { throw RemoteError.nodeIdentityMismatch }
    }
}
