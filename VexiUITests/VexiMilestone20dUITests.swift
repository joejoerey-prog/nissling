import CoreGraphics
import XCTest

// Milestone 20d: Apple Notes in Settings and chat. The fake notes (launch argument) replace the
// real file, and the index is a throwaway one, so nothing touches the user's notes.
final class VexiMilestone20dUITests: XCTestCase {
    private let launchArgs = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                              "--vexi-fake-apple-notes"]

    @MainActor
    func testNotesSwitchOnAnswersWithSourceAndOffRefuses() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        // Off by default: the fixed line says where the switch is.
        send("/notes boiler", in: app)
        XCTAssertTrue(waitForReply(containing: "Apple Notes search is off", in: app), "Off must say so")

        var settings = openSettings(in: app, tab: "Privacy")
        let switchControl = toggle("appleNotesToggle", in: settings)
        XCTAssertTrue(switchControl.waitForExistence(timeout: 5))
        XCTAssertEqual(switchControl.value as? Int, 0, "Off by default")
        XCTAssertFalse(settings.staticTexts["appleNotesStatus"].exists, "No status while off")
        switchControl.click()
        let status = settings.staticTexts["appleNotesStatus"]
        XCTAssertTrue(waitUntil(timeout: 10) { status.exists && self.label(of: status).contains("2 notes read") }, "Counts must show")
        XCTAssertTrue(label(of: status).contains("1 locked skipped"))
        XCTAssertTrue(label(of: status).contains("1 deleted skipped"))
        app.typeKey("w", modifierFlags: .command)

        send("/notes sourdough", in: app)
        XCTAssertTrue(waitForReply(containing: "Sourdough starter", in: app), "The answer must name its source")
        XCTAssertTrue(app.links.matching(NSPredicate(format: "label CONTAINS 'Sourdough starter'")).firstMatch
            .waitForExistence(timeout: 5), "The source must be a link (only checked, never clicked)")

        settings = openSettings(in: app, tab: "Privacy")
        toggle("appleNotesToggle", in: settings).click()
        XCTAssertTrue(waitUntil { !settings.staticTexts["appleNotesStatus"].exists }, "Off must hide the status")
        app.typeKey("w", modifierFlags: .command)
        send("/notes sourdough please", in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { self.replies(in: app).filter { $0.contains("Apple Notes search is off") }.count == 2 },
                      "Off again must refuse")
    }

    @MainActor
    func testNotesDeleteIndexAsksThenClears() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Privacy")
        let switchControl = toggle("appleNotesToggle", in: settings)
        XCTAssertTrue(switchControl.waitForExistence(timeout: 5))
        switchControl.click()
        let status = settings.staticTexts["appleNotesStatus"]
        XCTAssertTrue(waitUntil(timeout: 10) { status.exists && self.label(of: status).contains("2 notes read") })

        let delete = settings.buttons["appleNotesDeleteIndex"]
        XCTAssertTrue(waitUntil { delete.isEnabled }, "Delete is off while reading")
        delete.click()
        let confirm = settings.sheets.buttons["appleNotesConfirmDeleteIndex"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete Index must ask first")
        confirm.click()
        XCTAssertTrue(waitUntil { self.label(of: status).contains("Nothing indexed") }, "The status must show nothing indexed")
        XCTAssertEqual(switchControl.value as? Int, 1, "Delete Index leaves the switch alone")
    }

    @MainActor
    func testAskFromMenuSearchesNotesAndNeverSavesAQuickNote() throws {
        continueAfterFailure = false
        let app = launch(launchArgs)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Privacy")
        let switchControl = toggle("appleNotesToggle", in: settings)
        XCTAssertTrue(switchControl.waitForExistence(timeout: 5))
        switchControl.click()
        let status = settings.staticTexts["appleNotesStatus"]
        XCTAssertTrue(waitUntil(timeout: 10) { status.exists && self.label(of: status).contains("2 notes read") })
        app.typeKey("w", modifierFlags: .command)

        let input = chatInput(in: app)
        input.click()
        input.typeText("/a")
        input.typeText("\r")
        XCTAssertTrue(waitUntil { (input.value as? String) == "/ask " }, "Return must pick /ask from the menu")
        input.typeText("sourdough\r")
        XCTAssertTrue(waitForReply(containing: "Sourdough starter", in: app), "The answer must name its source")
        XCTAssertFalse(replies(in: app).contains { $0.contains("Noted in Inbox.md") }, "A search must never save a quick note")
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
    private func replies(in app: XCUIApplication) -> [String] {
        app.staticTexts.matching(identifier: "VexiChatReply").allElementsBoundByIndex.map { label(of: $0) }
    }

    @MainActor
    private func waitForReply(containing text: String, in app: XCUIApplication) -> Bool {
        waitUntil(timeout: 10) { self.replies(in: app).contains { $0.contains(text) } }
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
    private func send(_ text: String, in app: XCUIApplication) {
        let input = chatInput(in: app)
        input.click()
        input.typeText(text + "\r")
    }

    // Opens the chat if needed and returns its input box.
    @MainActor
    private func chatInput(in app: XCUIApplication) -> XCUIElement {
        let dismiss = app.buttons["VexiBubbleDismiss"].firstMatch
        if dismiss.exists, dismiss.isHittable { dismiss.click() }
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { !bubble.exists }, "The thought bubble must be gone before opening the chat")
        let input = app.textFields["VexiChatInput"]
        if !input.exists {
            let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            centre.hover()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            centre.click()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        }
        return input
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
