import XCTest
@testable import NeoxApp

@MainActor
final class StagedMasterSelectionTests: XCTestCase {
    func testPreviewingUnpairedNearbyMasterDoesNotMutateCurrentMaster() {
        // No keychain secrets are written; the preview is purely a candidate.
        let live = RemoteMCPClient.shared
        let defaults = UserDefaults.standard
        let preferredBefore = defaults.string(forKey: "neox.preferredBridge")
        let nameBefore = defaults.string(forKey: "neox.selectedMasterName")
        let endpointBefore = defaults.string(forKey: "remoteMCPURL")
        let knownBefore = defaults.dictionary(forKey: "neox.knownMastersV1") as? [String: String]
        let liveName = live.selectedMasterName
        let liveURL = live.endpoint
        let candidate = RemoteMCPClient(persistSelection: false)
        candidate.selectMaster(name: "nearby-unpaired-fixture",
                               advertisedURL: "https://unpaired-fixture.invalid/mcp")
        XCTAssertEqual(candidate.selectedMasterName, "nearby-unpaired-fixture")
        XCTAssertEqual(candidate.endpoint, "https://unpaired-fixture.invalid/mcp")
        XCTAssertFalse(candidate.connected)
        XCTAssertEqual(defaults.string(forKey: "neox.preferredBridge"), preferredBefore)
        XCTAssertEqual(defaults.string(forKey: "neox.selectedMasterName"), nameBefore)
        XCTAssertEqual(defaults.string(forKey: "remoteMCPURL"), endpointBefore)
        XCTAssertEqual(defaults.dictionary(forKey: "neox.knownMastersV1") as? [String: String], knownBefore)
        XCTAssertEqual(live.selectedMasterName, liveName)
        XCTAssertEqual(live.endpoint, liveURL)
    }
}
