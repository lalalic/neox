import Foundation
import XCTest
@testable import NeoY

final class NeoHarnessInstallerTests: XCTestCase {
    private func fixture() throws -> (home: URL, source: URL, revision: String) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("neo-harness-test-\(UUID())")
        let source = home.appendingPathComponent("payload")
        let revision = String(repeating: "a", count: 40)
        for p in [source.appendingPathComponent("bin"), source.appendingPathComponent("agents"),
                  source.appendingPathComponent("skills"), home.appendingPathComponent(".local/bin")] {
            try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
        }
        let manifest: [String: Any] = ["name": "neo-harness-rust", "revision": revision,
                                       "entrypoint": "bin/neo", "productionInstall": false]
        try JSONSerialization.data(withJSONObject: manifest).write(to: source.appendingPathComponent("manifest.json"))
        try "# Default test rules\n".write(to: source.appendingPathComponent("default-global-AGENTS.md"),
                                            atomically: true, encoding: .utf8)
        let binary = source.appendingPathComponent("bin/neo")
        try "#!/bin/sh\nif [ \"$1\" = \"--help\" ]; then exit 0; fi\nexit 1\n".write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return (home, source, revision)
    }

    func testFreshSignedHarnessInstallAndIdempotentReadback() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.home) }
        let message = try NeoHarnessInstaller.install(from: f.source, home: f.home)
        XCTAssertTrue(message.contains(f.revision))
        let launcher = f.home.appendingPathComponent(".local/bin/neo")
        XCTAssertEqual(NeoHarnessInstaller.installedLauncher(home: f.home), launcher)
        let target = f.home.appendingPathComponent(".neo/versions/harness/versions/\(f.revision)/bin/neo")
        XCTAssertEqual(launcher.resolvingSymlinksInPath().path, target.path)
        XCTAssertEqual(try NeoHarnessInstaller.validatedRevision(at: target.deletingLastPathComponent()
            .deletingLastPathComponent()), f.revision)
        let globalRules = f.home.appendingPathComponent(".agents/AGENTS.md")
        XCTAssertEqual(try String(contentsOf: globalRules, encoding: .utf8), "# Default test rules\n")
        try "# Personal rules\n".write(to: globalRules, atomically: true, encoding: .utf8)
        XCTAssertNoThrow(try NeoHarnessInstaller.install(from: f.source, home: f.home))
        XCTAssertEqual(try String(contentsOf: globalRules, encoding: .utf8), "# Personal rules\n")
    }

    func testUnknownUserOwnedCLIIsNeverOverwritten() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.home) }
        let foreign = f.home.appendingPathComponent("user-neo")
        try "private".write(to: foreign, atomically: true, encoding: .utf8)
        let launcher = f.home.appendingPathComponent(".local/bin/neo")
        try FileManager.default.createSymbolicLink(at: launcher, withDestinationURL: foreign)
        let result = try NeoHarnessInstaller.install(from: f.source, home: f.home)
        XCTAssertTrue(result.contains("preserving"))
        XCTAssertEqual(launcher.resolvingSymlinksInPath().path, foreign.path)
        XCTAssertEqual(try String(contentsOf: foreign, encoding: .utf8), "private")
    }

    func testKnownLegacyNpmLinkMigratesToRustHarness() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.home) }
        let launcher = f.home.appendingPathComponent(".local/bin/neo")
        let npm = f.home.appendingPathComponent(".local/lib/node_modules/@lalalic/neo/.bin/neo.mjs")
        try FileManager.default.createSymbolicLink(at: launcher, withDestinationURL: npm)
        XCTAssertTrue(NeoHarnessInstaller.replaceableLauncher(launcher, home: f.home))
        _ = try NeoHarnessInstaller.install(from: f.source, home: f.home)
        XCTAssertNotEqual(launcher.resolvingSymlinksInPath().path, npm.path)
        XCTAssertNotNil(NeoHarnessInstaller.installedLauncher(home: f.home))
    }

    func testTamperedManifestCannotInstall() throws {
        let f = try fixture()
        defer { try? FileManager.default.removeItem(at: f.home) }
        let manifest = f.source.appendingPathComponent("manifest.json")
        try "{}".write(to: manifest, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try NeoHarnessInstaller.install(from: f.source, home: f.home))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.home.appendingPathComponent(".local/bin/neo").path))
    }
}
