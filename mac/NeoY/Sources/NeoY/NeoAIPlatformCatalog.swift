import Foundation

/// Neo.app only presents providers with the full installed Official
/// setup-neo/status-neo Pilot contract. Setup remains provider-owned.
/// A user-owned Local Action does not silently become an official connector.
struct NeoAIPlatform: Hashable, Sendable, Identifiable {
    let id: String
    let title: String

    static func validID(_ id: String) -> Bool {
        id.range(of: "^[a-z][a-z0-9_-]{0,62}$", options: .regularExpression) != nil
    }
}

enum NeoAIPlatformCatalog {
    static func decode(_ platformList: Data,
                       profile: (String) throws -> Data) throws -> [NeoAIPlatform] {
        guard let IDs = try JSONSerialization.jsonObject(with: platformList) as? [String] else {
            throw NSError(domain: "NeoAIPlatformCatalog", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid WebHelm platform list"])
        }
        var result: [NeoAIPlatform] = []
        for id in Set(IDs).sorted() where NeoAIPlatform.validID(id) {
            guard let data = try? profile(id),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["platform"] as? String == id,
                  let actions = object["actions"] as? [[String: Any]],
                  let setup = actions.first(where: {
                      $0["name"] as? String == "setup-neo"
                  }),
                  let status = actions.first(where: {
                      $0["name"] as? String == "status-neo"
                  }),
                  let setupData = try? JSONSerialization.data(withJSONObject: setup),
                  let statusData = try? JSONSerialization.data(withJSONObject: status),
                  NeoConnectAI.supportsPilot(setupData, statusData, platform: id) else {
                continue
            }
            let label = (object["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.append(NeoAIPlatform(id: id,
                title: !label.isEmpty && label.count <= 64 ? label : id))
        }
        return result
    }

    static func decodeBulk(_ data: Data) throws -> [NeoAIPlatform] {
        guard let profiles = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw NSError(domain: "NeoAIPlatformCatalog", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid WebHelm bulk platform profiles"])
        }
        var byID: [String: Data] = [:]
        var duplicates = Set<String>()
        for profile in profiles {
            guard let id = profile["platform"] as? String, NeoAIPlatform.validID(id) else { continue }
            if byID[id] != nil { duplicates.insert(id) }
            byID[id] = try JSONSerialization.data(withJSONObject: profile)
        }
        for id in duplicates { byID.removeValue(forKey: id) }
        let ids = try JSONSerialization.data(withJSONObject: byID.keys.sorted())
        return try decode(ids) { id in byID[id] ?? Data() }
    }

    static func installed() throws -> [NeoAIPlatform] {
        let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/webhelm")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return [] }
        let env = ProcessInfo.processInfo.environment.merging(["PATH": NeoCLISetup.nodeEnvironmentPath]) { _, configured in configured }
        let bulk = try NeoCLISetup.runCLI(executable: executable,
            arguments: ["platform", "profile", "--all"], environment: env)
        if bulk.status == 0, let raw = bulk.stdout.data(using: .utf8) {
            return try decodeBulk(raw)
        }
        // Older installed runtimes can still connect; only an unsupported
        // option falls back to the existing per-platform discovery path.
        guard bulk.stderr.contains("invalid platform or action name: --all") ||
              bulk.stderr.contains("unknown platform: --all") ||
              bulk.stderr.contains("unknown command") else {
            throw NSError(domain: "NeoAIPlatformCatalog", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot read WebHelm platform profiles."])
        }
        let list = try NeoCLISetup.runCLI(executable: executable,
                                          arguments: ["platform", "list"], environment: env)
        guard list.status == 0, let data = list.stdout.data(using: .utf8) else { return [] }
        return try decode(data) { id in
            let output = try NeoCLISetup.runCLI(executable: executable,
                arguments: ["platform", "profile", id], environment: env)
            guard output.status == 0, let raw = output.stdout.data(using: .utf8) else {
                throw NSError(domain: "NeoAIPlatformCatalog", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Cannot inspect WebHelm platform \(id)"])
            }
            return raw
        }
    }
}
