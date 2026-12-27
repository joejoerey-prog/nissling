import CoreGraphics
import XCTest

// Milestone 14b: the morning mail triage bubble. The fake mail (launch argument) replaces
// Mail, and --vexi-fast-triage (honoured only with --vexi-test-preferences) lets it run now.
// The fake model doesn't know the triage prompt, so the list is in date order ("not ranked").
final class VexiMilestone14bUITests: XCTestCase {
    private let launchArgs = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                              "--vexi-fake-mail", "--vexi-fast-triage"]

    @MainActor
    func testTriageSwitchOffShowsNothing() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        // Off by default, even with Mail on: no run, no bubble.
        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        XCTAssertEqual(toggle("VexiTriageToggle", in: settings).value as? Int, 0, "Triage must start off")
        app.typeKey("w", modifierFlags: .command)

        RunLoop.current.run(until: Date().addingTimeInterval(6))
        XCTAssertFalse(bubbleText(in: app).contains("unread"), "No triage bubble while the switch is off")
        XCTAssertFalse(bubbleText(in: app).contains("Reading your mail"), "No triage run while the switch is off")
    }

    @MainActor
    func testTriageBubbleHasFixedLineAndTapOpensList() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        turnTriageOn(in: app)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 15) { self.bubbleText(in: app).contains("unread") }, "The triage bubble must appear")
        let line = bubbleText(in: app)
        XCTAssertFalse(line.contains("Lunch on Friday?"), "The bubble holds counts only, never a subject")
        XCTAssertFalse(line.contains("Quarterly numbers"), "The bubble holds counts only, never a subject")
        XCTAssertFalse(line.contains("Mail last synced"), "No synced line without the synced argument")

        bubble.click()
        XCTAssertTrue(waitUntil(timeout: 10) { self.replies(in: app).contains { $0.contains("Lunch on Friday?") } },
                      "Tapping the bubble must open the chat with the list")
    }

    @MainActor
    func testTriageShowsSyncedLineAndGroupedRow() throws {
        continueAfterFailure = false
        let app = launch(launchArgs + ["--vexi-fake-mail-synced"])
        defer { app.terminate() }

        turnTriageOn(in: app)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 15) { self.bubbleText(in: app).contains("Mail last synced") }, "The bubble must show the synced line")

        bubble.click()
        XCTAssertTrue(waitUntil(timeout: 10) {
            self.replies(in: app).contains { $0.contains("Mail last synced") && $0.contains("(2 emails)") }
        }, "The chat list must show the synced line and a grouped row")
    }

    // Cloud on: the triage still runs. Checks the list comes and the fake cloud posts no reply
    // in the chat. It does NOT prove the triage prompt never reached the cloud (the fake cloud
    // only answers chat messages); that rests on the code using the local client only.
    @MainActor
    func testTriageWithCloudOnStaysLocal() throws {
        continueAfterFailure = false
        let app = launch(launchArgs + ["--vexi-fake-cloud"])
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Chat")
        let cloudToggle = toggle("VexiCloudToggle", in: settings)
        cloudToggle.click()
        let accept = settings.sheets.buttons["VexiCloudAcceptDisclosure"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 5), "Cloud must show the disclosure first")
        accept.click()
        XCTAssertTrue(waitUntil { cloudToggle.value as? Int == 1 })
        app.typeKey("w", modifierFlags: .command)

        turnTriageOn(in: app)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 15) { self.bubbleText(in: app).contains("unread") }, "Triage must still run with cloud on")
        bubble.click()
        XCTAssertTrue(waitUntil(timeout: 10) { self.replies(in: app).contains { $0.contains("Lunch on Friday?") } })
        XCTAssertFalse(replies(in: app).contains { $0.contains("Fake cloud reply") }, "The cloud must not answer the triage")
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

    @MainActor
    private func turnTriageOn(in app: XCUIApplication) {
        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        let triage = toggle("VexiTriageToggle", in: settings)
        XCTAssertTrue(waitUntil { triage.isEnabled }, "Mail on: the triage can be switched on")
        triage.click()
        XCTAssertTrue(waitUntil { triage.value as? Int == 1 }, "Triage must switch on")
        let runNow = settings.buttons["VexiTriageRunNow"]
        XCTAssertTrue(waitUntil { runNow.isEnabled })
        runNow.click()
        app.typeKey("w", modifierFlags: .command)
    }

    @MainActor
    private func bubbleText(in app: XCUIApplication) -> String {
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        return bubble.exists ? label(of: bubble) : ""
    }

    @MainActor
    private func replies(in app: XCUIApplication) -> [String] {
        app.staticTexts.matching(identifier: "VexiChatReply").allElementsBoundByIndex.map { label(of: $0) }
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

    @MainActor
    private func toggle(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        let checkbox = window.checkBoxes[identifier]
        return checkbox.waitForExistence(timeout: 2) ? checkbox : window.switches[identifier]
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
