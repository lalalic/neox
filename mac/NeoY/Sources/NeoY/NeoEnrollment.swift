import CryptoKit
import Foundation
import Security

/// Optional owner-authorized enrollment during Neo.app setup.
/// A trusted Neo owner provides one short-lived, single-use invitation file.
/// This client never sends the generated installation key to the server.
enum NeoEnrollment {
    struct Receipt: Decodable {
        let enrolled: Bool
        let id: String
        let label: String
    }

    static func enrollIfInvited(
        identityDirectory: URL = NeoYPaths.layout.home.appendingPathComponent("data/identity"),
        session: URLSession = .shared,
        endpoint: URL = URL(string: "https://api.qili2.com/decision/v1/enroll")!,
        configureRelay: Bool = true
    ) async -> Bool {
        let fileManager = FileManager.default
        let identity = identityDirectory.appendingPathComponent("api-key")
        let inviteFile = identityDirectory.appendingPathComponent("enrollment.invite")
        let pending = identityDirectory.appendingPathComponent(".pending-api-key")
        // Do not overwrite an existing installation identity.
        if fileManager.fileExists(atPath: identity.path) { return false }
        guard let attributes = try? fileManager.attributesOfItem(atPath: inviteFile.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
              let invitation = try? String(contentsOf: inviteFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              validHex(invitation) else { return false }
        do {
            try fileManager.createDirectory(at: identityDirectory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            let installationKey: String
            if fileManager.fileExists(atPath: pending.path) {
                guard let attrs = try? fileManager.attributesOfItem(atPath: pending.path),
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777) & 0o077 == 0,
                      let stored = try? String(contentsOf: pending, encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      validHex(stored) else { return false }
                installationKey = stored
            } else {
                var random = [UInt8](repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
                    return false
                }
                installationKey = random.map { String(format: "%02x", $0) }.joined()
                try installationKey.write(to: pending, atomically: true, encoding: .utf8)
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pending.path)
            }
            let digest = SHA256.hash(data: Data(installationKey.utf8))
                .map { String(format: "%02x", $0) }.joined()
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 12
            request.setValue("Bearer \(invitation)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["keyHash": digest])
            let (payload, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  payload.count < 2048,
                  let result = try? JSONDecoder().decode(Receipt.self, from: payload),
                  result.enrolled, !result.id.isEmpty else { return false }
            try fileManager.moveItem(at: pending, to: identity)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: identity.path)
            try fileManager.removeItem(at: inviteFile)
            // May run after the initial startup prepare; install the Relay
            // provider config immediately after a successful enrollment.
            if configureRelay { try NeoYPaths.prepare() }
            return true
        } catch {
            // Leave private pending key + invitation for a safe idempotent retry.
            return false
        }
    }

    private static func validHex(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
}
