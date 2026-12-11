import Foundation
import XCTest
@testable import NeoY

final class NeoAIPlatformCatalogTests: XCTestCase {
    func testCatalogIncludesOnlyWebHelmOfficialSetupNeoAction() throws {
        let ids = Data(#"["local","grok","claude","gemini","z","bad name","grok"]"#.utf8)
        let profiles: [String: String] = [
            "grok": #"{"platform":"grok","display_name":"Grok","actions":[{"name":"setup-neo","source":"Official","platform":"grok","fields":{"endpoint":{},"connector_name":{}},"output":{"required":["success"],"properties":{"success":{"type":"boolean"}}}},{"name":"status-neo","source":"Official","platform":"grok","fields":{"connector_name":{}}}]}"#,
            "claude": #"{"platform":"claude","display_name":"Claude","actions":[{"name":"setup-neo","source":"Local","platform":"claude"}]}"#,
            "gemini": #"{"platform":"gemini","display_name":"Gemini","actions":[{"name":"new-turn","source":"Official","platform":"gemini"}]}"#,
            "z": #"{"platform":"z","display_name":"Z.ai","actions":[{"name":"setup-neo","source":"Official","platform":"not-z"}]}"#,
            "local": #"{"platform":"local","display_name":"Local","actions":[]}"#
        ]
        let result = try NeoAIPlatformCatalog.decode(ids) { id in Data((profiles[id] ?? "{}").utf8) }
        XCTAssertEqual(result, [NeoAIPlatform(id: "grok", title: "Grok")])
    }

    func testNewPlatformAppearsWithoutNeoAppSourceChange() throws {
        let result = try NeoAIPlatformCatalog.decode(Data(#"["next_ai"]"#.utf8)) { _ in
            Data(#"{"platform":"next_ai","display_name":"Next AI","actions":[{"name":"setup-neo","source":"Official","platform":"next_ai","fields":{"endpoint":{},"connector_name":{}},"output":{"required":["success"],"properties":{"success":{"type":"boolean"}}}},{"name":"status-neo","source":"Official","platform":"next_ai","fields":{"connector_name":{}}}]}"#.utf8)
        }
        XCTAssertEqual(result, [NeoAIPlatform(id: "next_ai", title: "Next AI")])
    }

    func testPilotContractRequiresOfficialConnectorOnlyStatusAndTypedSetup() {
        let setup = Data(#"{"platform":"claude","name":"setup-neo","source":"Official","fields":{"endpoint":{},"connector_name":{}},"output":{"required":["success"],"properties":{"success":{"type":"boolean"}}}}"#.utf8)
        let status = Data(#"{"platform":"claude","name":"status-neo","source":"Official","fields":{"connector_name":{}}}"#.utf8)
        let legacy = Data(#"{"platform":"claude","name":"status-neo","source":"Official","fields":{"connector_name":{},"endpoint":{}}}"#.utf8)
        XCTAssertTrue(NeoConnectAI.supportsPilot(setup, status, platform: "claude"))
        XCTAssertFalse(NeoConnectAI.supportsPilot(setup, legacy, platform: "claude"))
        XCTAssertFalse(NeoConnectAI.supportsPilot(setup, status, platform: "grok"))
        XCTAssertFalse(NeoConnectAI.supportsPilot(status, status, platform: "claude"))
    }

    func testRejectsMalformedOrUnsafeIdentifiers() throws {
        for value in ["", "", "bad name", "../../etc", "__proto__", "https://x.com", String(repeating: "a", count: 64)] {
            XCTAssertFalse(NeoAIPlatform.validID(value))
        }
        XCTAssertTrue(NeoAIPlatform.validID("grok"))
        XCTAssertTrue(NeoAIPlatform.validID("next_ai_2"))
        XCTAssertThrowsError(try NeoAIPlatformCatalog.decode(Data(#"{"not":"an array"}"#.utf8)) { _ in Data() })
    }

    func testBulkCatalogPreservesOfficialFilteringAndRejectsDuplicateProfiles() throws {
        let grok = #"{"platform":"grok","display_name":"Grok","actions":[{"name":"setup-neo","source":"Official","platform":"grok","fields":{"endpoint":{},"connector_name":{}},"output":{"required":["success"],"properties":{"success":{"type":"boolean"}}}},{"name":"status-neo","source":"Official","platform":"grok","fields":{"connector_name":{}}}]}"#
        let local = #"{"platform":"local","actions":[{"name":"setup-neo","source":"Local"}]}"#
        let blocked = #"{"platform":"broken","blocked":true}"#
        let raw = Data(("["+grok+","+local+","+blocked+"]").utf8)
        XCTAssertEqual(try NeoAIPlatformCatalog.decodeBulk(raw), [NeoAIPlatform(id:"grok",title:"Grok")])
        XCTAssertEqual(try NeoAIPlatformCatalog.decodeBulk(Data(("["+grok+","+grok+"]").utf8)), [])
        XCTAssertThrowsError(try NeoAIPlatformCatalog.decodeBulk(Data("{}".utf8)))
        XCTAssertTrue(NeoConnectAI.validSetupSessionID("1234567890abcdef"))
        XCTAssertFalse(NeoConnectAI.validSetupSessionID("../another-session"))
    }
}
