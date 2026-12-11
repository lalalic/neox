import AppKit
import XCTest
@testable import NeoY

@available(macOS 14.0, *)
final class NeoSpriteJevTests: XCTestCase {
    func testJevSelectsOnlyAllowedGesturesWithConfidence() throws {
        let good = try JSONSerialization.data(withJSONObject: [
            "answers": ["gesture": ["type": "choice", "choice": "jump", "confidence": 0.91]]
        ])
        XCTAssertEqual(NeoSpriteJev.parseChoice(good, mood: .completed), .jump)
        XCTAssertNil(NeoSpriteJev.parseChoice(good, mood: .working), "Jev may not override safety state")
        let low = try JSONSerialization.data(withJSONObject: [
            "answers": ["gesture": ["type": "choice", "choice": "jump", "confidence": 0.21]]
        ])
        XCTAssertNil(NeoSpriteJev.parseChoice(low, mood: .completed))
        XCTAssertNil(NeoSpriteJev.parseChoice(Data("not-json".utf8), mood: .completed))
    }
    func testStateInputCannotContainToolArgsOrRawUserContent() {
        XCTAssertEqual(NeoSpriteJev.moodLabel(.working), "operation_active")
        XCTAssertEqual(Set(NeoSpriteJev.allowed(.attention).keys), ["approach", "signal", "hover"])
        XCTAssertEqual(Set(NeoSpriteJev.allowed(.idle).keys),
                       ["stroll", "rest", "glide", "orbit", "hover"])
        XCTAssertEqual(NeoSpriteJev.allowed(.idle)["glide"], .glide)
        XCTAssertEqual(NeoSpriteJev.allowed(.idle)["orbit"], .orbit)
        XCTAssertEqual(NeoSpriteJev.allowed(.completed)["twirl"], .twirl)
        XCTAssertEqual(NeoSpriteJev.allowed(.attention)["signal"], .wave)
    }
}
