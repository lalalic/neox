import CryptoKit
import Foundation

/// Durable installation identity, independent of the hostname or OAuth issuer.
/// The private key never leaves the installation.
enum NeoMobileNodeIdentity {
    private static let lock = NSLock()
    private static let keyFile = NeoYPaths.supportDirectory.appendingPathComponent("mobile-node-identity.key")

    static func loadKey(at file: URL) throws -> P256.Signing.PrivateKey {
        try lock.withLock {
            if FileManager.default.fileExists(atPath: file.path) {
                return try P256.Signing.PrivateKey(rawRepresentation: Data(contentsOf: file))
            }
            let key = P256.Signing.PrivateKey()
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try key.rawRepresentation.write(to: file, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return key
        }
    }

    static func id(for key: P256.Signing.PublicKey) -> String {
        SHA256.hash(data: key.x963Representation).map { String(format: "%02x", $0) }.joined()
    }

    static var nodeID: String? {
        (try? loadKey(at: keyFile)).map { id(for: $0.publicKey) }
    }

    static func proof(challenge: String, canonicalURL: String?, key: P256.Signing.PrivateKey) throws -> Data {
        guard UUID(uuidString: challenge) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let url = canonicalURL ?? ""
        let publicKey = key.publicKey.x963Representation.base64EncodedString()
        let payload = Data("neo-mobile-node-v1\n\(challenge)\n\(url)".utf8)
        let signature = try key.signature(for: payload).derRepresentation.base64EncodedString()
        return try JSONSerialization.data(withJSONObject: [
            "nodeId": id(for: key.publicKey), "publicKey": publicKey,
            "remoteURL": url, "challenge": challenge, "signature": signature
        ])
    }

    static func response(challenge: String) throws -> Data {
        try proof(challenge: challenge, canonicalURL: NeoYDeploymentSettingsStore.load().publicMCPURL,
                  key: loadKey(at: keyFile))
    }
}
