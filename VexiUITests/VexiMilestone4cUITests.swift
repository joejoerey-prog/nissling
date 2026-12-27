import CoreGraphics
import XCTest

// Milestone 4c: cloud chat through OpenRouter. The fake cloud client and an in-memory key
// stand in for OpenRouter and the Keychain, so the tests never touch the network, money or
// the user's settings. --vexi-fake-cloud seeds a ready setup (key, rate, caps, cheap model)
// in the isolated test preferences; the disclosure still has to be accepted in Settings.
final class VexiMilestone4cUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences",
                               "--vexi-fake-model", "--vexi-test-memory-folder", "--vexi-fake-cloud"]

    @MainActor
    func testCloudIsOffByDefaultAndChatStaysLocal() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Chat")
        XCTAssertEqual(toggle("VexiCloudToggle", in: settings).value as? Int, 0, "Cloud chat must start off")
        app.typeKey("w", modifierFlags: .command)

        send("hello", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Fake reply to: hello") }, "The local model must answer")
        XCTAssertFalse(app.staticTexts["VexiChatCloudLabel"].exists, "No cloud label while cloud chat is off")
    }

    @MainActor
    func testCancellingTheDisclosureLeavesCloudOff() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Chat")
        let cloudToggle = toggle("VexiCloudToggle", in: settings)
        cloudToggle.click()
        let cancel = disclosureButton("VexiCloudCancelDisclosure", title: "Cancel", in: settings)
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Turning cloud on must show the disclosure first")
        cancel.click()
        XCTAssertTrue(waitUntil { cloudToggle.value as? Int == 0 }, "Cancelling must leave cloud chat off")
    }

    @MainActor
    func testAcceptedDisclosureSendsChatToTheCloudAndLearningStaysLocal() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        turnCloudOn(in: app)
        send("fact Prefers tea", in: app)
        XCTAssertTrue(app.staticTexts["VexiChatCloudLabel"].waitForExistence(timeout: 5), "The chat must show the cloud model")
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { self.label(of: reply).contains("Fake cloud reply to: fact Prefers tea") },
                      "The cloud model must answer")
        // The fake local model is the only one that extracts memories, so a remembered
        // fact shows learning stayed local.
        XCTAssertTrue(notice("Remembered: Prefers tea", in: app).waitForExistence(timeout: 10),
                      "Learning must still happen, on the local model")

        let settings = openSettings(in: app, tab: "Chat")
        XCTAssertTrue(settings.staticTexts["VexiCloudLastReply"].waitForExistence(timeout: 5),
                      "The reply's cost must be shown")
    }

    @MainActor
    func testMessageOverTheCapIsRefused() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch + ["--vexi-fake-cloud-expensive"])
        defer { app.terminate() }

        turnCloudOn(in: app)
        send("hello", in: app)
        let error = app.staticTexts["VexiChatError"]
        XCTAssertTrue(error.waitForExistence(timeout: 10), "An over-cap message must be refused")
        XCTAssertTrue(label(of: error).contains("Not sent"))
        XCTAssertFalse(app.staticTexts["VexiChatReply"].exists, "Nothing may be sent or answered")
    }

    @MainActor
    func testUseLocalModelTurnsCloudOff() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        turnCloudOn(in: app)
        chooseMenuItem("Use Local Model", in: app)
        send("hello", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Fake reply to: hello") }, "The local model must answer")
        XCTAssertFalse(app.staticTexts["VexiChatCloudLabel"].exists)
    }

    @MainActor
    func testRemovingTheKeyTurnsCloudOff() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = turnCloudOn(in: app, closeSettings: false)
        settings.buttons["VexiCloudRemoveKey"].firstMatch.click()
        XCTAssertTrue(waitUntil { self.toggle("VexiCloudToggle", in: settings).value as? Int == 0 },
                      "Removing the key must turn cloud chat off")
        XCTAssertTrue(settings.staticTexts["VexiCloudBlocker"].waitForExistence(timeout: 5), "Settings must say a key is needed")
        XCTAssertTrue(settings.secureTextFields["VexiCloudKeyField"].waitForExistence(timeout: 5))
    }

    // MARK: - Helpers

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    @discardableResult
    @MainActor
    private func turnCloudOn(in app: XCUIApplication, closeSettings: Bool = true) -> XCUIElement {
        let settings = openSettings(in: app, tab: "Chat")
        let cloudToggle = toggle("VexiCloudToggle", in: settings)
        cloudToggle.click()
        let accept = disclosureButton("VexiCloudAcceptDisclosure", title: "I Understand, Turn On", in: settings)
        XCTAssertTrue(accept.waitForExistence(timeout: 5), "Turning cloud on must show the disclosure first")
        accept.click()
        XCTAssertTrue(waitUntil { cloudToggle.value as? Int == 1 }, "Accepting must turn cloud chat on")
        if closeSettings { app.typeKey("w", modifierFlags: .command) }
        return settings
    }

    // Query the sheet's button: the Touch Bar can hold an unclickable copy.
    @MainActor
    private func disclosureButton(_ identifier: String, title: String, in settings: XCUIElement) -> XCUIElement {
        let byID = settings.sheets.buttons[identifier].firstMatch
        return byID.waitForExistence(timeout: 2) ? byID : settings.sheets.buttons[title].firstMatch
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Opens the chat by clicking Vexi if it isn't open, then sends a message.
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        let input = app.textFields["VexiChatInput"]
        if !input.exists {
            let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            centre.hover()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            centre.click()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        }
        // The input can be rebuilt after it appears; wait again before clicking.
        XCTAssertTrue(input.waitForExistence(timeout: 5), "The chat input must still be there")
        input.click()
        input.typeText(text + "\r")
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
    private func notice(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    @MainActor
    private func label(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
