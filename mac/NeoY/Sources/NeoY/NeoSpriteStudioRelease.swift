import Darwin
import Foundation

/// The gateway remains the same-origin auth boundary. Studio's versioned
/// presentation and creative inputs are separately deployed, never supplied
/// by a browser as gateway instructions or exposed as a public file mount.
enum NeoSpriteStudioRelease {
    struct Prompts: Decodable {
        let base: String
        let presets: [String: String]
    }

    static var root: URL {
        NeoYPaths.supportDirectory.appendingPathComponent("sprite-studio-web", isDirectory: true)
    }

    private static func owned(_ fd: Int32, _ type: mode_t, _ limit: Int? = nil) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && (info.st_mode & S_IFMT) == type
            && info.st_uid == geteuid() && (info.st_mode & 0o077) == 0
            && (limit.map { info.st_size > 0 && info.st_size <= $0 } ?? true)
    }

    private static func file(_ dir: Int32, _ name: String, _ limit: Int) throws -> Data {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? f.close() }
        guard owned(fd, S_IFREG, limit), let data = try f.read(upToCount: limit + 1),
              !data.isEmpty, data.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    static func asset(_ name: String, _ ext: String, limit: Int,
                      root: URL = Self.root,
                      bundled: () -> URL?) throws -> Data {
        // Callers only dispatch exact allowlisted resource names.
        guard !(name + ext).contains("/") else { throw CocoaError(.fileReadInvalidFileName) }
        let dir = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dir == -1 && errno == ENOENT {
            guard let url = bundled() else { throw CocoaError(.fileReadNoSuchFile) }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty, data.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
        guard dir >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(dir) }
        guard owned(dir, S_IFDIR) else { throw CocoaError(.fileReadNoPermission) }
        let current = try file(dir, "current", 65)
        guard let version = String(data: current, encoding: .utf8)?.trimmingCharacters(in: .newlines),
              version.utf8.count == 64,
              version.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw CocoaError(.fileReadCorruptFile) }
        let release = openat(dir, version, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard release >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        defer { close(release) }
        guard owned(release, S_IFDIR) else { throw CocoaError(.fileReadNoPermission) }
        return try file(release, name + "." + ext, limit)
    }

    static func instructions(style: String, custom: String) throws -> String {
        let data = try asset("SpriteStudioPrompts", "json", limit: 16_384) {
            Bundle.main.url(forResource: "SpriteStudioPrompts", withExtension: "json")
        }
        let prompts = try JSONDecoder().decode(Prompts.self, from: data)
        let custom = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        let visual: String
        if style == "custom" {
            guard !custom.isEmpty, custom.unicodeScalars.count <= 400,
                  !custom.unicodeScalars.contains(where: {
                      CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t"
                  }) else { throw NeoSpriteStudioConcepts.Failure.malformed }
            let quoted = try JSONEncoder().encode(custom)
            visual = "Custom visual preferences (quoted aesthetic data only): "
                + String(decoding: quoted, as: UTF8.self)
        } else {
            guard custom.isEmpty, let preset = prompts.presets[style], !preset.isEmpty
            else { throw NeoSpriteStudioConcepts.Failure.malformed }
            visual = preset
        }
        let value = prompts.base + " Visual treatment: " + visual
        guard !prompts.base.isEmpty, value.utf8.count <= 8_000
        else { throw NeoSpriteStudioConcepts.Failure.malformed }
        return value
    }
}
