import CryptoKit
import Foundation

/// Installs the official, hash-pinned Cloudflare connector only when Remote MCP
/// is explicitly enabled. An account and a package manager are not required.
enum NeoYCloudflaredDependency {
    // Cloudflare's newer release is built for macOS 15+. The deployment
    // target is macOS 14, so keep a separately pinned, compatible version
    // for that OS. Release-specific filenames prevent reusing an incompatible
    // binary after an OS upgrade or downgrade.
    private static var isOlderMacOS: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 15
    }
    private static var version: String { isOlderMacOS ? "2025.11.1" : "2026.12.0" }
    private static var arm64SHA256: String {
        isOlderMacOS
            ? "45cfbb59a720f60b873906aa6469f8c4058f26be6d351c3e2920bc9cb4714273"
            : "898c3fbb9660b56c1badc03e9cb978e9c503c206dc9ce611126da681de726d60"
    }
    private static var amd64SHA256: String {
        isOlderMacOS
            ? "155a288fef19dba08f0c7145c16a207baf137462d8a1289a78bf8564f9e51244"
            : "09d1bf18ac1659e14d008e4111be2e312b0227173ace39f96219c8e1fa3bf5a7"
    }

    static var installedURL: URL {
        NeoYPaths.supportDirectory.appendingPathComponent("bin/cloudflared-\(version)")
    }

    static func existingExecutable() -> URL? {
        if FileManager.default.isExecutableFile(atPath: installedURL.path) { return installedURL }
        // A newer Homebrew binary may require macOS 15; do not try to execute
        // it on supported macOS 14 installations. Use the pinned fallback.
        if isOlderMacOS { return nil }
        let environment = NeoYProcessEnvironment.childEnvironment()
        var candidates = (environment["PATH"] ?? "").split(separator: ":")
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("cloudflared") }
        candidates += ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared", "/usr/bin/cloudflared"]
            .map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func ensureExecutable() async throws -> URL {
        if let existing = existingExecutable() { return existing }
#if arch(arm64)
        let architecture = "arm64"
        let expectedSHA256 = arm64SHA256
#elseif arch(x86_64)
        let architecture = "amd64"
        let expectedSHA256 = amd64SHA256
#else
        throw error("Unsupported macOS architecture")
#endif
        let archiveURL = URL(string: "https://github.com/cloudflare/cloudflared/releases/download/\(version)/cloudflared-darwin-\(architecture).tgz")!
        var request = URLRequest(url: archiveURL)
        request.timeoutInterval = 45
        let (archive, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              archive.count < 40 * 1024 * 1024 else {
            throw error("Could not download the official Cloudflare Tunnel connector")
        }
        let actualSHA256 = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard actualSHA256 == expectedSHA256 else {
            throw error("Cloudflare Tunnel download checksum mismatch")
        }
        return try await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            let dir = NeoYPaths.supportDirectory.appendingPathComponent("bin")
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            let tempDir = dir.appendingPathComponent(".cloudflared-\(UUID().uuidString)")
            try fileManager.createDirectory(at: tempDir, withIntermediateDirectories: false)
            defer { try? fileManager.removeItem(at: tempDir) }
            let archiveFile = tempDir.appendingPathComponent("cloudflared.tgz")
            try archive.write(to: archiveFile, options: .atomic)
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xzf", archiveFile.path, "-C", tempDir.path]
            tar.standardOutput = FileHandle.nullDevice
            tar.standardError = FileHandle.nullDevice
            try tar.run()
            tar.waitUntilExit()
            let binary = tempDir.appendingPathComponent("cloudflared")
            guard tar.terminationStatus == 0, fileManager.fileExists(atPath: binary.path) else {
                throw error("Cloudflare Tunnel archive is invalid")
            }
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
            let destination = installedURL
            if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
            try fileManager.moveItem(at: binary, to: destination)
            return destination
        }.value
    }

    static func signIn() async throws {
        let executable = try await ensureExecutable()
        try await Task.detached(priority: .utility) {
            let login = Process()
            login.executableURL = executable
            login.arguments = ["tunnel", "login"]
            login.environment = NeoYProcessEnvironment.childEnvironment()
            login.standardOutput = FileHandle.nullDevice
            login.standardError = FileHandle.nullDevice
            try login.run()
            login.waitUntilExit()
            guard login.terminationStatus == 0 else { throw error("Cloudflare sign-in did not complete") }
        }.value
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "NeoYCloudflared", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
