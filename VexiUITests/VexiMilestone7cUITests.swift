import CoreGraphics
import XCTest

// Milestone 7c: reminders set in chat. `--vexi-fast-reminders` turns minutes into seconds
// and the 10-minute snooze into 10 seconds, and UI tests keep reminders in memory only, so
// nothing touches the user's real reminders. Typed in lower case: XCUITest's typeText can
// drop shifted characters.
final class VexiMilestone7cUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fast-reminders"]

    @MainActor
    func testAReminderIsConfirmedShownSnoozedAndDone() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let input = openChat(in: app)
        input.typeText("remind me in 2 minutes to stretch\r")
        let reply = app.staticTexts.matching(identifier: "VexiChatReply").firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) { reply.exists && self.text(of: reply).contains("stretch") },
                      "Nissling must confirm the reminder with its text")
        XCTAssertFalse(text(of: reply).contains("Fake reply"), "A reminder must never go to the model")
        app.typeKey(.escape, modifierFlags: [])

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { bubble.exists && bubble.label.contains("stretch") },
                      "The reminder must show in the bubble when due")
        XCTAssertFalse(app.buttons["VexiBubbleDismiss"].exists, "A reminder has Done and Snooze, not dismiss")

        app.buttons["VexiBubbleReminderSnooze"].click()
        XCTAssertTrue(waitUntil(timeout: 3) { !bubble.exists }, "Snooze must hide it")
        XCTAssertTrue(waitUntil(timeout: 15) { bubble.exists && bubble.label.contains("stretch") },
                      "A snoozed reminder must come back")

        app.buttons["VexiBubbleReminderDone"].click()
        XCTAssertTrue(waitUntil(timeout: 3) { !bubble.exists }, "Done must hide it")
        let settings = openSettings(in: app, tab: "Helpers")
        XCTAssertTrue(settings.staticTexts["VexiRemindersEmpty"].waitForExistence(timeout: 5),
                      "A reminder marked Done is removed")
    }

    @MainActor
    func testSettingsListsAndDeletesReminders() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let input = openChat(in: app)
        input.typeText("remind me in 2 hours to call sam\r")
        let replies = app.staticTexts.matching(identifier: "VexiChatReply")
        XCTAssertTrue(waitUntil(timeout: 5) { replies.count == 1 })
        input.typeText("remind me in 3 hours to pay rent\r")
        XCTAssertTrue(waitUntil(timeout: 5) { replies.count == 2 })
        input.typeText("remind me to water the plants\r")
        XCTAssertTrue(waitUntil(timeout: 5) { replies.count == 3 })
        XCTAssertTrue(text(of: replies.element(boundBy: 2)).hasPrefix("When?"), "With no time, Nissling must ask")
        app.typeKey(.escape, modifierFlags: [])

        let settings = openSettings(in: app, tab: "Helpers")
        let items = settings.staticTexts.matching(identifier: "VexiReminderText")
        XCTAssertTrue(waitUntil(timeout: 5) { items.count == 2 }, "Only the two reminders with a time are saved")
        XCTAssertEqual(items.allElementsBoundByIndex.map(text(of:)), ["call sam", "pay rent"], "Soonest first")

        settings.buttons.matching(identifier: "VexiReminderDelete").firstMatch.click()
        XCTAssertTrue(waitUntil(timeout: 3) { items.count == 1 })
        XCTAssertEqual(text(of: items.firstMatch), "pay rent")

        settings.buttons["VexiRemindersDeleteAll"].click()
        let confirm = app.buttons["VexiRemindersConfirmDeleteAll"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Delete All must ask first")
        confirm.click()
        XCTAssertTrue(settings.staticTexts["VexiRemindersEmpty"].waitForExistence(timeout: 3))
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10),
                      "Companion must appear")
        return app
    }

    @MainActor
    private func openChat(in app: XCUIApplication) -> XCUIElement {
        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.click()
        return input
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
    private func text(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return condition()
    }

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
}
