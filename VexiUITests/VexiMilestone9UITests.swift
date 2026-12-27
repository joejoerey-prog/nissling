import CoreGraphics
import XCTest

// Milestone 9: press-to-listen. The fake listener types a canned transcript, so the tests
// never use the microphone or ask for permission.
final class VexiMilestone9UITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-listener"]

    @MainActor
    func testListeningIsOffByDefault() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Chat")
        XCTAssertEqual(toggle("VexiListenToggle", in: settings).value as? Int, 0, "Listening must start off")
        app.typeKey("w", modifierFlags: .command)
        openChat(in: app)
        XCTAssertFalse(app.buttons["VexiChatListen"].exists, "No Listen button while the switch is off")
    }

    @MainActor
    func testPressToListenFillsTheTextFieldAndNeverSends() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Chat")
        toggle("VexiListenToggle", in: settings).click()
        app.typeKey("w", modifierFlags: .command)
        openChat(in: app)

        let listen = app.buttons["VexiChatListen"].firstMatch
        XCTAssertTrue(listen.waitForExistence(timeout: 5), "The Listen button must appear once switched on")
        listen.click()
        XCTAssertTrue(app.staticTexts["VexiChatListening"].waitForExistence(timeout: 5), "The chat must say it's listening")
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(waitUntil { companion.label.contains("listening") }, "Nissling must show it's listening")

        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(waitUntil { (input.value as? String)?.contains("Fake spoken words from the microphone") == true },
                      "The transcript must fill the text field")
        listen.click()
        XCTAssertTrue(waitUntil { !app.staticTexts["VexiChatListening"].exists }, "Stop must end listening")
        XCTAssertTrue(waitUntil { !companion.label.contains("listening") })
        XCTAssertFalse(app.staticTexts["VexiChatUserMessage"].exists, "Nothing may be sent without the user pressing Send")
        XCTAssertEqual(input.value as? String, "Fake spoken words from the microphone", "The words stay for the user to check")
    }

    // MARK: - Helpers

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
    private func openChat(in app: XCUIApplication) {
        chooseMenuItem("Talk to Nissling", in: app)
        XCTAssertTrue(app.textFields["VexiChatInput"].waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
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
