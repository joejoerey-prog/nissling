import CoreGraphics
import XCTest

final class VexiSetupGuideUITests: XCTestCase {
    // Finding A: the Get started window must be reachable after first run, from the menu bar.
    @MainActor
    func testGetStartedMenuItemOpensSetupGuide() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-fake-model"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10), "Companion must appear")

        for _ in 0..<2 { // The second click must reuse the open window, not add one.
            openVexiStatusMenu(in: app)
            let item = app.menuItems["Get Started…"]
            XCTAssertTrue(item.waitForExistence(timeout: 3))
            waitForVexiMenuLayout(item)
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            XCTAssertTrue(app.windows["VexiSetupGuide"].waitForExistence(timeout: 5),
                          "Get Started… must open the setup guide")
        }
        XCTAssertEqual(app.windows.matching(identifier: "VexiSetupGuide").count, 1)
    }

    // Critique fix 1: with a model ready, the steps collapse and Start chatting opens the chat.
    @MainActor
    func testReadyGuideStartsChat() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-fake-model"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10), "Companion must appear")

        openVexiStatusMenu(in: app)
        let item = app.menuItems["Get Started…"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        let guide = app.windows["VexiSetupGuide"]
        let start = guide.buttons["VexiSetupStartChat"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "A ready guide must offer Start chatting")
        XCTAssertFalse(guide.buttons["Check again"].exists, "The steps must collapse once ready")
        start.click()
        XCTAssertTrue(guide.waitForNonExistence(timeout: 5), "Start chatting must close the guide")
        XCTAssertTrue(app.buttons["VexiChatClose"].waitForExistence(timeout: 5), "Start chatting must open the chat")
    }
}
