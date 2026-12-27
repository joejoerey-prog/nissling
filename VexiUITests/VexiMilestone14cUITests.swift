import CoreGraphics
import XCTest

// Milestone 14c: after the morning triage, the actions show a second bubble and a list. The
// fake mail and the fake writer replace Mail (launch arguments), and the fake model picks the
// first two messages, so nothing real is read, drafted or flagged. To-dos are not tried here:
// they need a memory vault, and the unit tests cover them.
final class VexiMilestone14cUITests: XCTestCase {
    private let launchArgs = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                              "--vexi-fake-mail", "--vexi-fast-triage"]

    @MainActor
    func testActionSwitchesStartOffAndNeedTriageOn() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        for id in ["VexiTriageDraftsToggle", "VexiTriageFlagsToggle", "VexiTriageTodosToggle"] {
            XCTAssertEqual(toggle(id, in: settings).value as? Int, 0, "\(id) must start off")
            XCTAssertFalse(toggle(id, in: settings).isEnabled, "\(id) needs the triage on")
        }
    }

    // "/mail" with the switches off: a fixed line, no chat message, no mail check.
    @MainActor
    func testSlashMailWhenOffGivesALineAndNoReply() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let input = openChat(in: app)
        paste("/mail", into: input)
        input.typeKey(.return, modifierFlags: [])
        let status = app.staticTexts["VexiSlashStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { self.label(of: status).contains("Turn on Mail and Morning mail triage") })
        XCTAssertTrue(replies(in: app).isEmpty, "Nothing is added to the conversation")
        XCTAssertFalse(bubbleText(in: app).contains("Reading your mail"), "No check starts")
    }

    // "/sync": Mail off gives the off line; Mail on gives the done line (the fake mail never touches Mail).
    @MainActor
    func testSlashSyncOffAndOn() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let input = openChat(in: app)
        paste("/sync", into: input)
        input.typeKey(.return, modifierFlags: [])
        let status = app.staticTexts["VexiSlashStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { self.label(of: status).contains("Turn on Mail in Settings first.") })
        XCTAssertTrue(replies(in: app).isEmpty, "Nothing is added to the conversation")

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        app.typeKey("w", modifierFlags: .command)
        let chat = openChat(in: app)
        paste("/sync", into: chat)
        chat.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { self.label(of: status).contains("Asked Mail to fetch new mail.") })
        XCTAssertTrue(replies(in: app).isEmpty, "Nothing is added to the conversation")
    }

    // Picking "mail" from the "/" menu runs the check without filling the box.
    @MainActor
    func testSlashMailMenuPickRunsTheCheck() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        let triage = toggle("VexiTriageToggle", in: settings)
        XCTAssertTrue(waitUntil { triage.isEnabled })
        triage.click()
        XCTAssertTrue(waitUntil { triage.value as? Int == 1 })
        app.typeKey("w", modifierFlags: .command)

        let input = openChat(in: app)
        paste("/ma", into: input)
        let row = app.buttons.matching(identifier: "VexiSlashCommand").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.click()
        XCTAssertTrue(waitUntil { (input.value as? String ?? "").isEmpty }, "The box is cleared, not filled with /mail")
        XCTAssertTrue(waitUntil(timeout: 15) { self.bubbleText(in: app).contains("unread") }, "The check shows its bubble")
        XCTAssertTrue(replies(in: app).isEmpty || !replies(in: app).contains { $0.contains("Fake reply") })
    }

    @MainActor
    func testDraftsAndFlagsShowASecondBubbleAndAList() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Helpers")
        toggle("VexiMailToggle", in: settings).click()
        let triage = toggle("VexiTriageToggle", in: settings)
        XCTAssertTrue(waitUntil { triage.isEnabled })
        triage.click()
        XCTAssertTrue(waitUntil { triage.value as? Int == 1 })
        for id in ["VexiTriageDraftsToggle", "VexiTriageFlagsToggle"] {
            let action = toggle(id, in: settings)
            XCTAssertTrue(waitUntil { action.isEnabled }, "\(id) is enabled once the triage is on")
            action.click()
            XCTAssertTrue(waitUntil { action.value as? Int == 1 })
        }
        let runNow = settings.buttons["VexiTriageRunNow"]
        XCTAssertTrue(waitUntil { runNow.isEnabled })
        runNow.click()
        app.typeKey("w", modifierFlags: .command)

        // The fake model picks messages 1 and 2; the second holds a secret, so it is flagged but not drafted.
        XCTAssertTrue(waitUntil(timeout: 20) { self.bubbleText(in: app).contains("Saved 1 draft, flagged 2.") },
                      "The second bubble must give the summary")
        XCTAssertFalse(bubbleText(in: app).contains("Lunch on Friday?"), "The bubble holds no subject")
        app.buttons["VexiBubbleText"].firstMatch.click()
        XCTAssertTrue(waitUntil(timeout: 10) {
            self.replies(in: app).contains { $0.contains("What I did:") && $0.contains("Draft saved: Sam Jones: Lunch on Friday?") }
        }, "Tapping the bubble must list what was done")
    }

    // MARK: - Helpers

    @MainActor
    private func openChat(in app: XCUIApplication) -> XCUIElement {
        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
        input.click()
        return input
    }

    // Pasted, not typed: XCUITest's typeText can drop punctuation.
    @MainActor
    private func paste(_ text: String, into input: XCUIElement) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        input.typeKey("v", modifierFlags: .command)
    }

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
