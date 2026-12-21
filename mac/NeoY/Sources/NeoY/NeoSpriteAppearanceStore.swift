import AppKit
import CryptoKit
import Darwin
import SceneKit

/// Persists only the current and immediately prior verified desktop 3D sprite.
/// The record is small JSON; model bytes live beside it as `models/<sha256>.glb`.
@MainActor
final class NeoSpriteAppearanceStore {
    static let shared = NeoSpriteAppearanceStore(
        root: NeoYPaths.supportDirectory.appendingPathComponent("sprite-appearance", isDirectory: true)
    )

    struct Snapshot: Codable, Equatable, Sendable {
        let revision: Int
        let activeSHA256: String?
        let canRevert: Bool
        let visible: Bool
        let recovered: Bool
        let storageAvailable: Bool
    }
    enum Failure: Error { case stale, reusedRequest, unavailable, noPrior }
    private struct Undo: Codable { let sha256: String? }
    private struct Receipt: Codable {
        let requestID: String
        let intent: String
    }
    private struct Record: Codable {
        let version: Int
        let revision: Int
        let active: String?
        let undo: Undo?
        let last: Receipt?
        static let initial = Record(version: 2, revision: 0, active: nil, undo: nil, last: nil)
    }
    /// Enough of any record version to keep the revision monotonic across upgrades.
    private struct Header: Decodable {
        let version: Int
        let revision: Int
    }

    private static let highestRevision = 9_000_000_000
    private let storage: AppearanceDisk
    private var record = Record.initial
    private var activeSHA: String?
    private var activeModel: NeoSpriteModelAsset.Model?
    private var recovered = false
    private var storageAvailable = true
    private weak var renderer: NeoSpriteRenderer?

    init(root: URL) {
        storage = AppearanceDisk(root: root)
        do {
            if let payload = try storage.read() {
                let header = try JSONDecoder().decode(Header.self, from: payload)
                guard (0..<Self.highestRevision).contains(header.revision) else { throw Failure.unavailable }
                switch header.version {
                case 1:
                    // Version 1 stored untextured GNM heads, which are retired. Keep the
                    // revision so stale browser tickets cannot replay, start from built-in.
                    record = Record(version: 2, revision: header.revision, active: nil, undo: nil, last: nil)
                case 2:
                    record = try JSONDecoder().decode(Record.self, from: payload)
                default:
                    throw Failure.unavailable
                }
                if let sha = record.active {
                    if let model = try? storage.model(sha).inspect() {
                        activeSHA = sha
                        activeModel = model
                    } else {
                        // Leave the record untouched; show the valid prior model if any,
                        // otherwise the built-in Sprite.
                        recovered = true
                        if let prior = record.undo?.sha256, let model = try? storage.model(prior).inspect() {
                            activeSHA = prior
                            activeModel = model
                        }
                    }
                }
            }
        } catch {
            storageAvailable = false
            recovered = true
        }
    }

    func attach(_ renderer: NeoSpriteRenderer) {
        self.renderer = renderer
        renderer.replaceBodyAppearance(with: activeModel.map(renderer.prepareBody))
    }

    func snapshot() -> Snapshot {
        Snapshot(revision: record.revision, activeSHA256: activeSHA,
                 canRevert: !recovered && record.undo != nil,
                 visible: renderer?.window?.isVisible == true, recovered: recovered,
                 storageAvailable: storageAvailable)
    }

    func apply(_ asset: NeoSpriteModelAsset, revision: Int, requestID: String,
               commitment: String) throws -> Snapshot {
        let intent = "apply:\(revision):\(commitment)"
        if try duplicateOrValid(revision, requestID, intent) { return snapshot() }
        if activeSHA == asset.sha256 { return snapshot() }
        let model = try asset.inspect()
        do { try storage.saveModel(asset) } catch { throw Failure.unavailable }
        return try commit(asset.sha256, model: model, undo: Undo(sha256: activeSHA),
                          receipt: Receipt(requestID: requestID, intent: intent))
    }

    func revert(revision: Int, requestID: String) throws -> Snapshot {
        let intent = "revert:\(revision)"
        if try duplicateOrValid(revision, requestID, intent) { return snapshot() }
        guard !recovered, let undo = record.undo else { throw Failure.noPrior }
        let prior = undo.sha256
        let model = try prior.map { try storage.model($0).inspect() }
        return try commit(prior, model: model, undo: nil, receipt: Receipt(requestID: requestID, intent: intent))
    }

    func fulfilled(revision: Int, requestID: String, commitment: String) throws -> Snapshot? {
        try duplicateOrValid(revision, requestID, "apply:\(revision):\(commitment)") ? snapshot() : nil
    }

    private func duplicateOrValid(_ expected: Int, _ requestID: String, _ intent: String) throws -> Bool {
        guard storageAvailable else { throw Failure.unavailable }
        if let previous = record.last, previous.requestID == requestID {
            guard previous.intent == intent else { throw Failure.reusedRequest }
            return true
        }
        guard record.revision == expected, expected < Self.highestRevision - 1 else { throw Failure.stale }
        return false
    }

    private func commit(_ sha: String?, model: NeoSpriteModelAsset.Model?,
                        undo: Undo?, receipt: Receipt) throws -> Snapshot {
        // Prebuild before committing, without touching the existing renderer.
        let candidate = model.flatMap { model in renderer.map { $0.prepareBody(model) } }
        let next = Record(version: 2, revision: record.revision + 1, active: sha, undo: undo, last: receipt)
        do { try storage.write(JSONEncoder().encode(next)) }
        catch { throw Failure.unavailable }
        record = next
        activeSHA = sha
        activeModel = model
        recovered = false
        renderer?.replaceBodyAppearance(with: candidate)
        storage.prune(keeping: Set([sha, undo?.sha256].compactMap { $0 }))
        return snapshot()
    }
}

private struct AppearanceDisk {
    let root: URL
    let limit = 4 * 1024 * 1024

    private func openDirectory(_ url: URL, create: Bool) throws -> Int32? {
        if create && mkdir(url.path, S_IRWXU) != 0 && errno != EEXIST {
            throw CocoaError(.fileWriteNoPermission)
        }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && !create && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0
        else { close(fd); throw CocoaError(.fileReadNoPermission) }
        return fd
    }

    private var models: URL { root.appendingPathComponent("models", isDirectory: true) }

    private func readFile(_ dir: Int32, _ name: String, limit: Int) throws -> Data? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? f.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), (info.st_mode & 0o077) == 0,
              info.st_size > 0, info.st_size <= limit,
              let data = try f.read(upToCount: limit + 1), !data.isEmpty, data.count <= limit
        else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private func writeFile(_ dir: Int32, _ name: String, _ data: Data) throws {
        let temp = UUID().uuidString + ".pending"
        let fd = openat(dir, temp, O_WRONLY | O_EXCL | O_CREAT | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
            try? f.close()
            unlinkat(dir, temp, 0)
        }
        try f.write(contentsOf: data)
        try f.synchronize()
        guard renameat(dir, temp, dir, name) == 0 else { throw CocoaError(.fileWriteUnknown) }
        // The renamed file is already the new source of truth.
        _ = fsync(dir)
    }

    func read() throws -> Data? {
        guard let dir = try openDirectory(root, create: false) else { return nil }
        defer { close(dir) }
        return try readFile(dir, "state.json", limit: limit)
    }

    func write(_ data: Data) throws {
        guard data.count <= limit, let dir = try openDirectory(root, create: true)
        else { throw CocoaError(.fileWriteOutOfSpace) }
        defer { close(dir) }
        try writeFile(dir, "state.json", data)
    }

    func model(_ sha: String) throws -> NeoSpriteModelAsset {
        guard NeoSpriteStudioGNM.hex(sha, size: 64), let dir = try openDirectory(models, create: false)
        else { throw NeoSpriteModelAsset.Failure.malformed }
        defer { close(dir) }
        guard let data = try readFile(dir, sha + ".glb", limit: NeoSpriteModelAsset.maxBytes)
        else { throw NeoSpriteModelAsset.Failure.malformed }
        return NeoSpriteModelAsset(sha256: sha, glb: data)
    }

    func saveModel(_ asset: NeoSpriteModelAsset) throws {
        guard NeoSpriteStudioGNM.hex(asset.sha256, size: 64),
              NeoSpriteModelAsset.digest(asset.glb) == asset.sha256 else { throw CocoaError(.fileWriteUnknown) }
        guard let parent = try openDirectory(root, create: true) else { throw CocoaError(.fileWriteNoPermission) }
        close(parent)
        guard let dir = try openDirectory(models, create: true) else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(dir) }
        if (try? readFile(dir, asset.sha256 + ".glb", limit: NeoSpriteModelAsset.maxBytes)) == asset.glb { return }
        try writeFile(dir, asset.sha256 + ".glb", asset.glb)
    }

    /// Remove model files that are neither active nor the single undo entry.
    func prune(keeping keep: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: models.path) else { return }
        for name in names where name.hasSuffix(".glb") && !keep.contains(String(name.dropLast(4))) {
            unlink(models.appendingPathComponent(name).path)
        }
    }
}
