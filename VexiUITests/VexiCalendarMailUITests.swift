import CoreGraphics
import XCTest

// Calendar and mail in chat. The fake calendar and fake inbox are made up and the fake
// calendar only records saves, so these tests never read or change the user's real
// calendar or mail, and never ask macOS for permission.
final class VexiCalendarMailUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-calendar", "--vexi-fake-mail"]

    @MainActor
    func testSwitchesAreOffByDefault() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        XCTAssertEqual(toggle("VexiCalendarToggle", in: settings).value as? Int, 0, "Calendar must start off")
        XCTAssertEqual(toggle("VexiCalendarWriteToggle", in: settings).value as? Int, 0, "Adding events must start off")
        XCTAssertEqual(toggle("VexiMailToggle", in: settings).value as? Int, 0, "Mail must start off")
    }

    @MainActor
    func testCalendarQuestionWhileOffSaysSo() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        send("any meetings tomorrow?", in: app)
        XCTAssertTrue(reply(containing: "Calendar is off", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    func testCalendarQuestionAnswersFromTheFakeAndHidesASecret() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiCalendarToggle", in: settings).click()
        app.typeKey("w", modifierFlags: .command)

        send("what's on tomorrow?", in: app)
        XCTAssertTrue(reply(containing: "Dentist", in: app).waitForExistence(timeout: 10), "The fake's events must be listed")
        XCTAssertTrue(reply(containing: "[hidden", in: app).exists, "A title that looks like a secret must be hidden")
        XCTAssertFalse(reply(containing: "hunter2", in: app).exists)
    }

    @MainActor
    func testEventDraftIsSavedOnlyAfterYes() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiCalendarWriteToggle", in: settings).click()
        app.typeKey("w", modifierFlags: .command)

        send("add lunch with Sam tomorrow at 1pm", in: app)
        XCTAssertTrue(reply(containing: "Lunch with Sam", in: app).waitForExistence(timeout: 10), "A draft must appear")
        XCTAssertFalse(reply(containing: "Saved:", in: app).exists, "Nothing is saved on the request itself")

        let input = app.textFields["VexiChatInput"]
        input.click()
        input.typeText("yes\r")
        XCTAssertTrue(reply(containing: "Saved:", in: app).waitForExistence(timeout: 10), "Yes must save the draft")
    }

    @MainActor
    func testMailQuestionAnswersFromTheFakeAndHidesACode() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        app.typeKey("w", modifierFlags: .command)

        send("any unread mail?", in: app)
        XCTAssertTrue(reply(containing: "Lunch on Friday?", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(reply(containing: "482913", in: app).exists, "A one-time code must be hidden")
        XCTAssertFalse(reply(containing: "Quarterly numbers", in: app).exists, "Read mail is left out of an unread question")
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
    private func send(_ text: String, in app: XCUIApplication) {
        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
        input.click()
        input.typeText(text + "\r")
    }

    @MainActor
    private func reply(containing text: String, in app: XCUIApplication) -> XCUIElement {
        // The reply text sits in the value on macOS; keep label too, as a fallback.
        app.staticTexts.matching(NSPredicate(format: "identifier == 'VexiChatReply' AND (label CONTAINS %@ OR value CONTAINS %@)", text, text)).firstMatch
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
}
