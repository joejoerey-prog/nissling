import CoreGraphics
import XCTest

// Milestone 20d stage 2: fact suggestions from notes. With the fake notes, the fake model and a throwaway
// store (all by launch argument), one round runs at launch with both switches on, so nothing touches the
// user's notes, settings, memories or Ollama.
final class VexiMilestone20d2UITests: XCTestCase {
    private let launchArgs = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                              "--vexi-test-memory-folder", "--vexi-fake-apple-notes", "--vexi-note-facts-now"]

    @MainActor
    func testSuggestionShowsItsSourceAndYesRemembersIt() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        openChat(in: app)
        XCTAssertTrue(app.staticTexts["VexiNoteFactText"].waitForExistence(timeout: 20), "The round must file a suggestion")
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'From your note: Sourdough starter'")).firstMatch
            .waitForExistence(timeout: 5), "The suggestion must name its source note")
        app.buttons["VexiNoteFactYes"].firstMatch.click()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Remembered: Feeds a sourdough starter daily.' OR value CONTAINS 'Remembered: Feeds a sourdough starter daily.'"))
            .firstMatch.waitForExistence(timeout: 5), "Yes must save the fact")
        XCTAssertTrue(waitUntil { !app.staticTexts["VexiNoteFactText"].exists }, "The row must go after Yes")
    }

    @MainActor
    func testNoRemovesTheSuggestion() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        openChat(in: app)
        XCTAssertTrue(app.staticTexts["VexiNoteFactText"].waitForExistence(timeout: 20), "The round must file a suggestion")
        app.buttons["VexiNoteFactNo"].firstMatch.click()
        XCTAssertTrue(waitUntil { !app.staticTexts["VexiNoteFactText"].exists }, "The row must go after No")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Remembered'")).firstMatch.exists,
                       "No must save nothing")

        // Settings reads the answer within a few seconds, with no new round.
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Privacy", in: app)
        XCTAssertTrue(settings.buttons["noteFactsCheckAll"].waitForExistence(timeout: 5), "Check All Notes must be there")
        let status = settings.staticTexts["noteFactsStatus"]
        XCTAssertTrue(waitUntil(timeout: 10) { status.exists && self.label(of: status).contains("0 waiting") },
                      "Answering must show 0 waiting")
    }

    @MainActor
    func testSettingsSwitchShowsStatusAndAppleNotesOffTurnsItOff() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Privacy", in: app)
        let facts = toggle("noteFactsToggle", in: settings)
        XCTAssertTrue(facts.waitForExistence(timeout: 5))
        XCTAssertEqual(facts.value as? Int, 1, "The test launch turns it on")
        let status = settings.staticTexts["noteFactsStatus"]
        XCTAssertTrue(waitUntil(timeout: 20) { status.exists && self.label(of: status).contains("notes checked") },
                      "The status must show counts")

        toggle("appleNotesToggle", in: settings).click()
        XCTAssertTrue(waitUntil { !status.exists }, "Apple Notes off must hide the status")
        XCTAssertEqual(facts.value as? Int, 0, "Apple Notes off must turn the facts switch off")
        XCTAssertFalse(facts.isEnabled, "The facts switch is disabled while Apple Notes search is off")
    }

    // MARK: - Helpers

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = launchArgs
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    // Opens the chat by clicking Vexi, once any bubble is gone.
    @MainActor
    private func openChat(in app: XCUIApplication) {
        let dismiss = app.buttons["VexiBubbleDismiss"].firstMatch
        if dismiss.exists, dismiss.isHittable { dismiss.click() }
        let input = app.textFields["VexiChatInput"]
        if !input.exists {
            let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            centre.hover()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            centre.click()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        }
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
