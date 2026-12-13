import XCTest

/// Explicitly targets the opt-in NEO_RN_PILOT build. This suite verifies real
/// native bridges using deterministic local presentation fixtures, not live
/// owner data and not a physically connected iPhone.
final class ReactPilotDetailUITests: XCTestCase {
    @MainActor
    func testReactJobDetailActivityMetadataAndReturn() {
        let app = XCUIApplication()
        app.launchArguments = ["-neo-jobs-ui-fixture"]
        app.launch()

        app.buttons["neoTopTabJobs"].tap()
        let row = app.buttons["neoRelayJobRow-fixture-8"]
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let back = app.buttons["neoRelayJobBack"]
        XCTAssertTrue(back.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["neoRelayJobMetadataToggle"].exists)
        XCTAssertTrue(app.staticTexts["Verified the model orientation using the front photo."]
            .waitForExistence(timeout: 12))
        let metadata = app.buttons["neoRelayJobMetadataToggle"]
        metadata.tap()
        XCTAssertTrue(app.staticTexts["Repository"].waitForExistence(timeout: 5))
        metadata.tap()
        XCTAssertFalse(app.staticTexts["Repository"].exists)
        back.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse(back.exists)
    }

    @MainActor
    func testReactChatRendersRichMarkdownAndNativeMarkcutPreview() {
        let app = XCUIApplication()
        app.launchArguments = ["-neo-chat-rich-fixture"]
        app.launch()

        let chat = app.buttons["neoTopTabChat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 20))
        chat.tap()
        XCTAssertTrue(app.staticTexts["RN Markdown Heading"].waitForExistence(timeout: 12),
                      "Markdown heading must be rendered, not stripped to plain text")
        XCTAssertTrue(app.staticTexts["let answer = 42"].waitForExistence(timeout: 8),
                      "Fenced code must survive the native-to-React bridge")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 12),
                      "Mermaid diagram should retain its restricted WKWebView")
        let preview = app.buttons["neoChatMarkcutPreview"]
        if !preview.isHittable { app.swipeUp() }
        XCTAssertTrue(preview.waitForExistence(timeout: 9),
                      "RN must expose a semantic Markcut preview action")
        preview.tap()
        XCTAssertTrue(app.navigationBars["Markcut preview"].waitForExistence(timeout: 10),
                      "Protected Markcut preview remains a native sheet")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["neoChatMarkcutPreview"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testReactReviewDetailRevisionAndProtectedNativePreviewReturn() {
        let app = XCUIApplication()
        app.launchArguments = ["-markcut-review-ui-fixture"]
        app.launch()

        app.buttons["neoTopTabReviews"].tap()
        let row = app.buttons["markcutReviewGroup"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let back = app.buttons["markcutReviewReturn"]
        XCTAssertTrue(back.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["markcutReviewOpenNative"].exists)
        XCTAssertTrue(app.scrollViews["markcutReviewDetails"].exists ||
                      app.otherElements["markcutReviewDetails"].exists,
                      "Revision detail must be RN, not the old SwiftUI modal")
        // Protected preview still belongs to native Swift, not JavaScript.
        app.buttons["markcutReviewOpenNative"].tap()
        let nativeClose = app.buttons["markcutReviewPreviewClose"]
        XCTAssertTrue(nativeClose.waitForExistence(timeout: 15))
        nativeClose.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        // Must be truly hittable, not merely present behind the native inbox.
        let interactable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"), object: back)
        XCTAssertEqual(XCTWaiter.wait(for: [interactable], timeout: 10), .completed)
        back.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
    }
}
