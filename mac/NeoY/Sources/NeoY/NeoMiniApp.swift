import CryptoKit
import Foundation
import Security

/// A mini app (小程序) installed by the Harness with `neo app install`.
/// The Harness owns the package, the process and `install.json`/`run.json`;
/// Neo.app reads them on each request, so installing or updating an app needs
/// no restart. Neo.app owns only `guest.json`.
struct NeoMiniApp {
    private struct Install: Decodable { let id: String; let active: String }
    private struct Manifest: Decodable {
        let schema: Int; let id, title, detail, mark, color: String
        let guest: Bool?; let server: String?; let order: Int?; let opens, was: String?
        let allows, native: [String]?
    }
    struct Run: Decodable { let port: UInt16; let token: String; let digest: String }
    private struct Guest: Codable { let keyHash: String }

    let id: String, title: String, detail: String, mark: String, color: String
    let allowsGuest: Bool, hasServer: Bool
    /// Permissions beyond the strict default, and what its service may ask of Neo.app.
    let allows: Set<String>, native: Set<String>
    let was: String?
    let web: URL, data: URL, digest: String
    var files: URL { data.appendingPathComponent("files", isDirectory: true) }
    var entry: String { "/apps/\(id)/" }
    var guestEntry: String { entry + "guest/" }
    var guestCookie: String { "__Secure-NeoAppGuest-\(id)" }

    static func validID(_ id: String) -> Bool {
        id.range(of: "^[a-z][a-z0-9-]{0,38}[a-z0-9]$", options: .regularExpression) != nil
    }
    static func isDigest(_ text: String) -> Bool { text.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil }

    static func load(_ id: String, home: URL) -> NeoMiniApp? {
        guard validID(id) else { return nil }
        let data = home.appendingPathComponent("data/mini-apps/\(id)", isDirectory: true), decoder = JSONDecoder()
        guard let raw = try? Data(contentsOf: data.appendingPathComponent("install.json")),
              let install = try? decoder.decode(Install.self, from: raw), install.id == id, isDigest(install.active) else { return nil }
        let package = home.appendingPathComponent("versions/mini-apps/\(id)/\(install.active)", isDirectory: true)
        guard let m = manifest(package, id: id) else { return nil }
        return NeoMiniApp(id: id, title: m.title, detail: m.detail, mark: m.mark, color: m.color,
                          allowsGuest: m.guest == true, hasServer: m.server != nil,
                          allows: Set(m.allows ?? []), native: Set(m.native ?? []), was: m.was,
                          web: package.appendingPathComponent("web", isDirectory: true), data: data, digest: install.active)
    }

    static func page(_ id: String) -> URL { URL(string: NeoPersonalBrowser.origin + "/apps/\(id)/")! }
    private static func names(_ folder: URL?) -> [String] { folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? [] }
    /// The installed app whose manifest says it had this address before.
    static func moved(from path: String, home: URL) -> NeoMiniApp? {
        guard path.count > 1, !path.hasPrefix("/apps/") else { return nil }
        let former = path.hasSuffix("/") ? path : path + "/"
        return names(home.appendingPathComponent("data/mini-apps")).lazy.compactMap { load($0, home: home) }.first { $0.was == former }
    }

    // MARK: home page

    struct Card { let id, title, detail, mark, color, path: String; let order: Int }
    /// `apps/` of the active Harness, beside the `bin/neo` its launcher points to.
    static var harnessApps: URL? {
        NeoCLISetup.cliPath()?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("apps", isDirectory: true)
    }
    /// Every app the owner can open: installed ones, and Harness folders whose
    /// manifest points to a page that already exists on this site (`opens`).
    static func cards(home: URL, harnessApps: URL?) -> [Card] {
        func card(_ m: Manifest, _ path: String) -> Card {
            Card(id: m.id, title: m.title, detail: m.detail, mark: m.mark, color: m.color, path: path, order: m.order ?? 100)
        }
        let installed = names(home.appendingPathComponent("data/mini-apps")).compactMap { id -> Card? in
            guard let app = load(id, home: home), let m = manifest(app.web.deletingLastPathComponent(), id: id) else { return nil }
            return card(m, app.entry)
        }
        let entries = names(harnessApps).compactMap { id -> Card? in
            guard validID(id), let folder = harnessApps?.appendingPathComponent(id), let m = manifest(folder, id: id), let path = m.opens,
                  path.range(of: "^(/[a-z0-9-]+)+/?$", options: .regularExpression) != nil else { return nil }
            return card(m, path)
        }
        let taken = Set(installed.map(\.id))
        return (installed + entries.filter { !taken.contains($0.id) }).sorted { ($0.order, $0.id) < ($1.order, $1.id) }
    }
    private static func manifest(_ folder: URL, id: String) -> Manifest? {
        (try? Data(contentsOf: folder.appendingPathComponent("mini-app.json")))
            .flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }.flatMap { $0.schema == 1 && $0.id == id ? $0 : nil }
    }
    func run() -> Run? {
        (try? Data(contentsOf: data.appendingPathComponent("run.json")))
            .flatMap { try? JSONDecoder().decode(Run.self, from: $0) }.flatMap { $0.digest == digest ? $0 : nil }
    }

    // MARK: guest links. Only a hash of the key is kept.

    private var guestFile: URL { data.appendingPathComponent("guest.json") }
    private static func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var guestIsOpen: Bool { allowsGuest && FileManager.default.fileExists(atPath: guestFile.path) }
    /// Makes a new key; the former link stops working at once.
    func newGuestKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CocoaError(.fileWriteUnknown) }
        let key = bytes.map { String(format: "%02x", $0) }.joined()
        try JSONEncoder().encode(Guest(keyHash: Self.hash(key))).write(to: guestFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: guestFile.path)
        return key
    }
    func closeGuest() throws {
        if FileManager.default.fileExists(atPath: guestFile.path) { try FileManager.default.removeItem(at: guestFile) }
    }
    func isGuest(_ key: String?) -> Bool {
        guard allowsGuest, let key, Self.isDigest(key), let raw = try? Data(contentsOf: guestFile),
              let guest = try? JSONDecoder().decode(Guest.self, from: raw) else { return false }
        return Self.same(Self.hash(key), guest.keyHash)
    }
    static func same(_ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count && zip(a.utf8, b.utf8).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
