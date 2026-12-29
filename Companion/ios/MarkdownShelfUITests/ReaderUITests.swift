import XCTest

final class ReaderUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor private func capture(_ label: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testInvalidAddressesStayInTheirForms() {
        let app = XCUIApplication()
        app.launch()
        let pair = app.buttons["Pair a Mac"]
        XCTAssertTrue(pair.waitForExistence(timeout: 8))
        capture("Welcome")
        pair.tap()
        let input = app.secureTextFields["Pairing code"]
        XCTAssertTrue(input.waitForExistence(timeout: 3))
        input.tap()
        input.typeText("not-a-code")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "isn’t a pairing code")).firstMatch.waitForExistence(timeout: 2))
        app.buttons["Cancel"].tap()
        app.buttons["Open from GitHub"].tap()
        let address = app.textFields.firstMatch
        XCTAssertTrue(address.waitForExistence(timeout: 3))
        address.tap()
        address.typeText("invalid")
        app.buttons["Find"].tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "isn’t a GitHub")).firstMatch.waitForExistence(timeout: 2))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(pair.waitForExistence(timeout: 3))
    }

    @MainActor func testPairReadRefreshOfflineAndForget() async throws {
        let peer = try LoopbackMac()
        defer { peer.stop() }
        let pairing = try await peer.start()
        let app = XCUIApplication()
        app.open(try XCTUnwrap(pairing.url))
        let confirm = app.alerts.buttons["Pair"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()

        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "Launch Notes.md")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12), app.debugDescription)
        capture("Paired Mac")
        row.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["On the trail"].waitForExistence(timeout: 8), app.debugDescription)
        capture("Online document")
        try "# Updated on the Mac\n\nLive changes arrived.\n".write(to: peer.note, atomically: true, encoding: .utf8)
        XCTAssertTrue(web.staticTexts["Updated on the Mac"].waitForExistence(timeout: 14))
        capture("Live update")

        peer.stop()
        app.terminate()
        app.launch()
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(web.staticTexts["Updated on the Mac"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Showing the copy saved on this device"].waitForExistence(timeout: 10))
        capture("Offline after relaunch")
        let options = app.buttons["Options for Test Mac"]
        if !options.exists { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(options.waitForExistence(timeout: 4), app.debugDescription)
        options.tap()
        app.buttons["Forget This Mac"].firstMatch.tap()
        app.buttons["Forget This Mac"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Pair a Mac"].waitForExistence(timeout: 4), app.debugDescription)
        XCTAssertFalse(row.exists)
        XCTAssertFalse(web.exists)
        capture("Forgotten Mac")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Pair a Mac"].waitForExistence(timeout: 6))
        XCTAssertFalse(row.exists)
    }
}
