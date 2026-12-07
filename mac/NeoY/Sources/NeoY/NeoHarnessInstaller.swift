import Foundation
import Darwin

/// Deploys the immutable Rust Harness shipped inside the signed Neo.app.
/// The Harness and CLI implementation remain owned by lalalic/neo; NeoY
/// only manages its user-local, versioned installation and launcher switch.
enum NeoHarnessInstaller {
    static func bundledRoot(bundle: Bundle = .main) -> URL? {
        guard let resources = bundle.resourceURL else { return nil }
        let root = resources.appendingPathComponent("NeoHarness", isDirectory: true)
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("manifest.json").path)
            ? root : nil
    }

    static func validatedRevision(at source: URL) throws -> String {
        let raw = try Data(contentsOf: source.appendingPathComponent("manifest.json"))
        guard let manifest = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
              manifest["name"] as? String == "neo-harness-rust",
              manifest["entrypoint"] as? String == "bin/neo",
              let revision = manifest["revision"] as? String,
              revision.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil,
              FileManager.default.fileExists(atPath: source.appendingPathComponent("agents").path),
              FileManager.default.fileExists(atPath: source.appendingPathComponent("skills").path),
              FileManager.default.isExecutableFile(atPath: source.appendingPathComponent("bin/neo").path),
              FileManager.default.fileExists(atPath: source.appendingPathComponent("default-global-AGENTS.md").path) else {
            throw NSError(domain: "NeoHarnessInstaller", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Signed app lacks a valid Rust Harness distribution"])
        }
        return revision
    }

    /// Do not overwrite user-defined executables, developer checkout launchers,
    /// or symlinks owned by another package. The old published npm link is the
    /// one known legacy install allowed to be replaced.
    static func replaceableLauncher(_ launcher: URL, home: URL) -> Bool {
        let fm = FileManager.default
        guard let destination = try? fm.destinationOfSymbolicLink(atPath: launcher.path) else {
            return !fm.fileExists(atPath: launcher.path)
        }
        let resolved = URL(fileURLWithPath: destination,
                           relativeTo: launcher.deletingLastPathComponent()).standardizedFileURL.path
        let managedRoot = home.appendingPathComponent(".neo/versions/harness/versions").standardizedFileURL.path + "/"
        let legacy = home.appendingPathComponent(
            ".local/lib/node_modules/@lalalic/neo/.bin/neo.mjs").standardizedFileURL.path
        return (resolved.hasPrefix(managedRoot) && resolved.hasSuffix("/bin/neo")) || resolved == legacy
    }

    static func installedLauncher(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let launcher = home.appendingPathComponent(".local/bin/neo")
        guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: launcher.path) else { return nil }
        let path = URL(fileURLWithPath: dest, relativeTo: launcher.deletingLastPathComponent()).standardizedFileURL
        return path.path.hasPrefix(home.appendingPathComponent(".neo/versions/harness/versions").path + "/") &&
               path.path.hasSuffix("/bin/neo") && FileManager.default.isExecutableFile(atPath: path.path)
            ? launcher : nil
    }

    static func install(from source: URL? = bundledRoot(),
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> String {
        guard let source else { throw NSError(domain: "NeoHarnessInstaller", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Neo.app is missing its signed Rust Harness payload"]) }
        let revision = try validatedRevision(at: source)
        let fm = FileManager.default
        let launcher = home.appendingPathComponent(".local/bin/neo")
        guard replaceableLauncher(launcher, home: home) else {
            return "CLI needs setup: preserving non-Neo managed launcher \(launcher.path)"
        }
        let versions = home.appendingPathComponent(".neo/versions/harness/versions", isDirectory: true)
        try fm.createDirectory(at: versions, withIntermediateDirectories: true)
        let target = versions.appendingPathComponent(revision, isDirectory: true)
        if !fm.fileExists(atPath: target.path) {
            let pending = versions.appendingPathComponent(".pending-\(UUID().uuidString)")
            try fm.copyItem(at: source, to: pending)
            do {
                guard try validatedRevision(at: pending) == revision else { throw NSError(
                    domain: "NeoHarnessInstaller", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Harness copy failed validation"]) }
                try fm.moveItem(at: pending, to: target)
            } catch {
                try? fm.removeItem(at: pending)
                throw error
            }
        }
        guard try validatedRevision(at: target) == revision else { throw NSError(
            domain: "NeoHarnessInstaller", code: 4,
            userInfo: [NSLocalizedDescriptionKey: "Existing Harness revision failed validation"]) }
        // `neo bootstrap` requires a user-owned global rules document. Create
        // the signed package's minimal starter only when none exists; never
        // replace the user's own AGENTS.md on upgrades or restarts.
        let globalRules = home.appendingPathComponent(".agents/AGENTS.md")
        if !fm.fileExists(atPath: globalRules.path),
           (try? fm.destinationOfSymbolicLink(atPath: globalRules.path)) == nil {
            try fm.createDirectory(at: globalRules.deletingLastPathComponent(), withIntermediateDirectories: true)
            let starter = try Data(contentsOf: target.appendingPathComponent("default-global-AGENTS.md"))
            try starter.write(to: globalRules, options: .atomic)
        }
        let executable = target.appendingPathComponent("bin/neo")
        // A tool that cannot even report its native help must never be made live.
        let probe = Process()
        probe.executableURL = executable
        probe.arguments = ["--help"]
        probe.standardOutput = FileHandle.nullDevice
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        probe.waitUntilExit()
        guard probe.terminationStatus == 0 else { throw NSError(
            domain: "NeoHarnessInstaller", code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Native Harness cannot execute on this Mac"]) }
        let directory = launcher.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".neo-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: temporary, withDestinationURL: executable)
        defer { try? fm.removeItem(at: temporary) }
        guard replaceableLauncher(launcher, home: home), rename(temporary.path, launcher.path) == 0 else {
            throw NSError(domain: "NeoHarnessInstaller", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "Cannot activate managed Neo CLI without replacing an unowned launcher"])
        }
        return "Native Neo Harness installed: \(revision)"
    }
}
