import AppKit
import CryptoKit
import Darwin
import SceneKit

/// Persists only the current and immediately prior verified desktop asset.
@MainActor
final class NeoSpriteAppearanceStore {
    static let shared = NeoSpriteAppearanceStore(
        root: NeoYPaths.supportDirectory.appendingPathComponent("sprite-appearance", isDirectory: true)
    )

    struct Snapshot: Codable, Equatable, Sendable {
        let revision: Int
        let activeSHA256: String?
        let expression: Int?
        let canRevert: Bool
        let visible: Bool
        let recovered: Bool
        let storageAvailable: Bool
    }
    enum Failure: Error { case stale, reusedRequest, unavailable, noPrior }
    private struct Undo: Codable { let asset: NeoSpriteGNMAsset? }
    private struct Receipt: Codable {
        let requestID: String
        let intent: String
    }
    private struct Record: Codable {
        let version: Int
        let revision: Int
        let active: NeoSpriteGNMAsset?
        let undo: Undo?
        let last: Receipt?
        static let initial = Record(version: 1, revision: 0, active: nil, undo: nil, last: nil)
    }

    private static let highestRevision = 9_000_000_000
    private let storage: AppearanceDisk
    private var record = Record.initial
    private var activeAsset: NeoSpriteGNMAsset?
    private var activeMesh: NeoSpriteGNMAsset.Mesh?
    private var recovered = false
    private var storageAvailable = true
    private weak var renderer: NeoSpriteRenderer?

    init(root: URL) {
        storage = AppearanceDisk(root: root)
        do {
            if let payload = try storage.read() {
                let loaded = try JSONDecoder().decode(Record.self, from: payload)
                guard loaded.version == 1, (0..<Self.highestRevision).contains(loaded.revision)
                else { throw Failure.unavailable }
                record = loaded
                if let asset = loaded.active {
                    if let verified = try? asset.inspect() {
                        activeAsset = asset
                        activeMesh = verified
                    } else {
                        // Leave the corrupt record untouched; keep displaying the
                        // valid prior asset if available, otherwise the built-in head.
                        recovered = true
                        if let prior = loaded.undo?.asset, let verified = try? prior.inspect() {
                            activeAsset = prior
                            activeMesh = verified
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
        renderer.replaceHeadAppearance(with: activeMesh?.node())
    }

    func snapshot() -> Snapshot {
        Snapshot(revision: record.revision, activeSHA256: activeAsset?.sha256,
                 expression: activeAsset?.expression, canRevert: !recovered && record.undo != nil,
                 visible: renderer?.window?.isVisible == true, recovered: recovered,
                 storageAvailable: storageAvailable)
    }

    func apply(_ asset: NeoSpriteGNMAsset, revision: Int, requestID: String,
               commitment: String) throws -> Snapshot {
        let intent = "apply:\(revision):\(commitment)"
        if try duplicateOrValid(revision, requestID, intent) { return snapshot() }
        if activeAsset?.sha256 == asset.sha256 && activeAsset?.expression == asset.expression { return snapshot() }
        let mesh = try asset.inspect()
        return try commit(asset, mesh: mesh, undo: Undo(asset: activeAsset), receipt: Receipt(requestID: requestID, intent: intent))
    }

    func revert(revision: Int, requestID: String) throws -> Snapshot {
        let intent = "revert:\(revision)"
        if try duplicateOrValid(revision, requestID, intent) { return snapshot() }
        guard !recovered, let undo = record.undo else { throw Failure.noPrior }
        let prior = undo.asset
        return try commit(prior, mesh: try prior?.inspect(), undo: nil, receipt: Receipt(requestID: requestID, intent: intent))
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

    private func commit(_ asset: NeoSpriteGNMAsset?, mesh: NeoSpriteGNMAsset.Mesh?,
                        undo: Undo?, receipt: Receipt) throws -> Snapshot {
        // Prebuild before committing, without touching the existing renderer.
        let candidate = renderer == nil ? nil : mesh?.node()
        let next = Record(version: 1, revision: record.revision + 1, active: asset, undo: undo, last: receipt)
        do { try storage.write(JSONEncoder().encode(next)) }
        catch { throw Failure.unavailable }
        record = next
        activeAsset = asset
        activeMesh = mesh
        recovered = false
        renderer?.replaceHeadAppearance(with: candidate)
        return snapshot()
    }
}

private struct AppearanceDisk {
    let root: URL
    let limit = 4 * 1024 * 1024

    private func openDirectory(create: Bool) throws -> Int32? {
        if create && mkdir(root.path, S_IRWXU) != 0 && errno != EEXIST {
            throw CocoaError(.fileWriteNoPermission)
        }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && !create && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & 0o077) == 0
        else { close(fd); throw CocoaError(.fileReadNoPermission) }
        return fd
    }

    func read() throws -> Data? {
        guard let dir = try openDirectory(create: false) else { return nil }
        defer { close(dir) }
        let fd = openat(dir, "state.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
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

    func write(_ data: Data) throws {
        guard data.count <= limit, let dir = try openDirectory(create: true)
        else { throw CocoaError(.fileWriteOutOfSpace) }
        defer { close(dir) }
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
        guard renameat(dir, temp, dir, "state.json") == 0 else { throw CocoaError(.fileWriteUnknown) }
        // The committed record is already the new source of truth after rename.
        _ = fsync(dir)
    }
}
