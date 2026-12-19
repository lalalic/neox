import XCTest

/// Targets the RN-only build. This suite verifies real
/// native bridges using deterministic local presentation fixtures, not live
/// owner data and not a physically connected iPhone.
final class ReactPilotDetailUITests: XCTestCase {
    @MainActor
    func testChatComposerSelectsADotsAgentAndSendsToOnlyThatSeat() {
        let app = XCUIApplication()
        app.launchArguments = ["-neo-dots-mobile-ui-fixture"]
        app.launch()
        let composer = app.textViews["neoChatComposer"]
        let destination = app.buttons["neoChatDestination"]
        XCTAssertTrue(destination.waitForExistence(timeout: 20))
        XCTAssertTrue(destination.label.contains("Neo Chat"))
        // The destination selector belongs at the bottom center of the composer,
        // rather than occupying a line above the message editor.
        XCTAssertGreaterThan(destination.frame.midY, composer.frame.midY)
        XCTAssertLessThan(abs(destination.frame.midX - composer.frame.midX), 24)
        destination.tap()
        XCTAssertTrue(app.buttons["neoChatChooseDefault"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["neoChatChooseDot-1"].waitForExistence(timeout: 10))
        let agent = app.buttons["neoChatChooseDot-2"]
        XCTAssertTrue(agent.waitForExistence(timeout: 10))
        agent.tap()
        XCTAssertTrue(app.staticTexts["What should I review?"].waitForExistence(timeout: 12))
        XCTAssertTrue(destination.label.contains("Video review"))
        XCTAssertTrue(composer.waitForExistence(timeout: 6))
        composer.coordinate(withNormalizedOffset: CGVector(dx:0.18,dy:0.45)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6), "The Dots composer must receive focus")
        composer.typeText("Check the opening scene.")
        app.buttons["neoChatSend"].tap()
        XCTAssertTrue(app.staticTexts["Check the opening scene."].waitForExistence(timeout: 10))
        destination.tap()
        let other = app.buttons["neoChatChooseDot-1"]
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.tap()
        XCTAssertTrue(app.staticTexts["What should I research?"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Check the opening scene."].exists)
        destination.tap()
        app.buttons["neoChatChooseDefault"].tap()
        XCTAssertTrue(destination.label.contains("Neo Chat"))
        XCTAssertFalse(app.staticTexts["Check the opening scene."].exists)
    }

    @MainActor
    func testConnectorPresentsPersonalCodeOnTheActionRow() {
        let app = XCUIApplication()
        app.launchArguments = ["-neo-personal-code-ui-fixture"]
        app.launch()
        let connector = app.buttons["neoTopTabConnector"]
        XCTAssertTrue(connector.waitForExistence(timeout: 20))
        connector.tap()
        let action = app.buttons["connectorGetPersonalSignInCode"]
        XCTAssertTrue(action.waitForExistence(timeout: 20))
        XCTAssertFalse(action.label.contains("012345"))
        action.tap()
        let inline = NSPredicate(format: "label CONTAINS %@", "012345")
        expectation(for: inline, evaluatedWith: action)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(action.label.hasPrefix("Get A Sign-In Code"))
        let code = app.staticTexts["connectorPersonalSignInCodeValue"]
        if code.exists { XCTAssertGreaterThan(code.frame.midX, action.frame.midX) }

        app.buttons["neoTopTabChat"].tap()
        connector.tap()
        XCTAssertTrue(action.waitForExistence(timeout: 8))
        expectation(for: NSPredicate(format: "NOT (label CONTAINS %@)", "012345"), evaluatedWith: action)
        waitForExpectations(timeout: 5)
    }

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
        // Primary row action opens the protected real video/review directly.
        // The RN revision-history intermediate must not be required.
        let nativeClose = app.buttons["markcutReviewPreviewClose"]
        XCTAssertTrue(nativeClose.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["markcutReviewReturn"].exists)
        // Direct requests must not construct a second full-screen Swift Inbox.
        XCTAssertTrue(app.otherElements["markcutReviewDirectPreview"].exists ||
                      app.navigationBars["markcutReviewDirectPreview"].exists,
                      "The native review itself must be the requested destination")
        XCTAssertFalse(app.buttons["markcutReviewInboxClose"].exists)
        nativeClose.tap()
        let interactable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [interactable], timeout: 12), .completed)
        XCTAssertTrue(row.exists)
    }
}
