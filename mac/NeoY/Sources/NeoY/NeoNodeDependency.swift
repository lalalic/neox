import Foundation

/// User-local verified Node runtime for Neo's required Skills and WebHelm.
/// Never mutates system Node, Homebrew, or a user's existing executable.
enum NeoNodeDependency {
    static let version = "22.23.3"
    #if arch(x86_64)
    static let archiveArch = "x64"
    static let checksum = "8a677b0219178efd6eb0e475457c4afb452b521a92f6e67845a73bd85727f2a8"
    #else
    static let archiveArch = "arm64"
    static let checksum = "23b25245dcfb9af7262f8ff142e9e2e0af025368117329e7a7458a51e5922f53"
    #endif

    static func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let message = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "NeoNodeDependency", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\(executable) \(arguments.first ?? ""): \(message.suffix(250))"])
        }
        return message
    }

    static func ensure(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> String {
        if let already = NeoCLISetup.nodeBinDirectory() {
            return "Compatible Node 22 toolchain: \(already.path)"
        }
        let fm = FileManager.default
        let opt = home.appendingPathComponent(".local/opt", isDirectory: true)
        try fm.createDirectory(at: opt, withIntermediateDirectories: true)
        let destination = opt.appendingPathComponent("neo-node22", isDirectory: true)
        let node = destination.appendingPathComponent("bin/node")
        if !fm.isExecutableFile(atPath: node.path) {
            let staged = opt.appendingPathComponent(".neo-node-\(UUID().uuidString)")
            try fm.createDirectory(at: staged, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staged) }
            let name = "node-v\(version)-darwin-\(archiveArch)"
            let archive = staged.appendingPathComponent("\(name).tar.gz")
            let url = "https://nodejs.org/dist/v\(version)/\(name).tar.gz"
            _ = try run("/usr/bin/curl", ["--fail", "--location", "--silent", "--show-error",
                                            "--retry", "2", "--max-time", "110", url, "--output", archive.path])
            let hash = try run("/usr/bin/shasum", ["-a", "256", archive.path])
                .split(separator: " ").first.map(String.init) ?? ""
            guard hash == checksum else {
                throw NSError(domain: "NeoNodeDependency", code: 21,
                              userInfo: [NSLocalizedDescriptionKey: "Node.js distribution checksum mismatch"])
            }
            _ = try run("/usr/bin/tar", ["-xzf", archive.path, "-C", staged.path])
            let extracted = staged.appendingPathComponent(name)
            guard fm.isExecutableFile(atPath: extracted.appendingPathComponent("bin/node").path),
                  fm.fileExists(atPath: extracted.appendingPathComponent("bin/npm").path),
                  fm.fileExists(atPath: extracted.appendingPathComponent("bin/npx").path) else {
                throw NSError(domain: "NeoNodeDependency", code: 22,
                              userInfo: [NSLocalizedDescriptionKey: "Incomplete Node.js release"])
            }
            if fm.fileExists(atPath: destination.path) { throw NSError(
                domain: "NeoNodeDependency", code: 23,
                userInfo: [NSLocalizedDescriptionKey: "Existing user Node directory is not a valid toolchain"])
            }
            try fm.moveItem(at: extracted, to: destination)
        }
        let prefix = home.appendingPathComponent(".local/bin", isDirectory: true)
        try fm.createDirectory(at: prefix, withIntermediateDirectories: true)
        for name in ["node", "npm", "npx"] {
            let link = prefix.appendingPathComponent(name)
            guard !fm.fileExists(atPath: link.path),
                  (try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil else { continue }
            try fm.createSymbolicLink(at: link, withDestinationURL: destination.appendingPathComponent("bin/\(name)"))
        }
        return "Verified Node.js \(version) installed in \(destination.path)"
    }
}
