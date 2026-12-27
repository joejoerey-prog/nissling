import CoreGraphics
import XCTest

// Web lookup, phase 1: the switch is off by default, and when on a lookup question
// shows the host being contacted and a reply. The fake lookup returns canned facts, so
// the test never touches the network, and the fake model is used for the reply.
final class VexiWebLookupUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences",
                               "--vexi-fake-model", "--vexi-fake-lookup"]

    @MainActor
    func testWebLookupIsOffByDefault() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Chat")
        let toggle = toggle("VexiSettingsWebLookup", in: settings)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? Int, 0, "Web lookup must start off")
    }

    @MainActor
    func testLookupShowsTheHostAndReplies() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        // Turn the switch on, then close Settings.
        let settings = openSettings(in: app, tab: "Chat")
        toggle("VexiSettingsWebLookup", in: settings).click()
        app.typeKey("w", modifierFlags: .command)

        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")

        input.click()
        input.typeText("what is Swift\r")

        // The host line appears while the lookup runs, then the model's reply arrives.
        let lookup = app.staticTexts["VexiChatLookup"]
        let sawHost = waitUntil(timeout: 10) {
            lookup.exists || app.staticTexts["VexiChatReply"].exists
        }
        XCTAssertTrue(sawHost, "Nissling must show the lookup host or a reply")
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "A reply must appear after the lookup")
    }

    @MainActor
    func testLookupDoesNothingWhileOff() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click()
        input.typeText("what is Swift\r")

        // A reply still comes (from the model), but no host line is shown.
        XCTAssertTrue(app.staticTexts["VexiChatReply"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["VexiChatLookup"].exists, "No lookup must run while the switch is off")
    }

    // MARK: Helpers

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    // SwiftUI shows a Form toggle as a checkbox or a switch, depending on the style.
    @MainActor
    private func toggle(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        let checkbox = window.checkBoxes[identifier]
        return checkbox.waitForExistence(timeout: 2) ? checkbox : window.switches[identifier]
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
