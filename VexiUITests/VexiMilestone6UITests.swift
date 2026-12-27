import CoreGraphics
import XCTest

// Milestone 6: the history diary. The scripted apps play TextEdit, Safari on a bank page
// (excluded by the user's title word "big bank") and Xcode, and the diary is kept in a
// throwaway test folder, so the tests never touch the user's history.
final class VexiMilestone6UITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-titles", "--vexi-test-history-folder"]

    @MainActor
    func testHistoryIsOffByDefaultAndRecordsNothing() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        XCTAssertEqual(toggle("VexiHistoryToggle", in: settings).value as? Int, 0, "History must start off")
        toggle("VexiAwarenessToggle", in: settings).click()
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        XCTAssertTrue(settings.staticTexts["VexiHistoryEmpty"].exists, "Nothing may be recorded while history is off")
    }

    @MainActor
    func testHistoryRecordsExcludesAsksAndForgets() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Privacy")
        let field = settings.textFields["VexiAwarenessTitleWordField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("big bank")
        settings.buttons["VexiAwarenessAddTitleWord"].click()
        showSettingsTab("Watching", in: app)
        toggle("VexiHistoryToggle", in: settings).click()
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        // Replay the scripted apps now that titles are on.
        chooseMenuItem("Pause Watching", in: app)
        chooseMenuItem("Resume Watching", in: app)

        let items = settings.staticTexts.matching(identifier: "VexiHistoryItem")
        XCTAssertTrue(waitUntil(timeout: 15) { Set(items.allElementsBoundByIndex.map(self.label(of:))).isSuperset(of: ["TextEdit", "An excluded app"]) },
                      "Finished stretches must appear in the history, the bank page only as an excluded app")
        let titlesShown = settings.staticTexts.matching(identifier: "VexiHistoryItemTitle").allElementsBoundByIndex.map(label(of:))
        XCTAssertFalse(titlesShown.contains { $0.contains("Bank") }, "An excluded window's title must never be stored")

        app.typeKey("w", modifierFlags: .command)
        send("what was I doing today", in: app)
        XCTAssertTrue(app.staticTexts["VexiChatReply"].waitForExistence(timeout: 10), "The local model must answer")

        let reopened = openSettings(in: app, tab: "Advanced")
        let diagnostics = reopened.staticTexts.matching(identifier: "VexiDiagnosticsLine").allElementsBoundByIndex.map(label(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("History question:") && !$0.contains("0 stretches") },
                      "The question must be answered from stored history")
        showSettingsTab("Watching", in: app)
        reopened.buttons["VexiHistoryForgetAll"].click()
        let confirm = reopened.sheets.buttons["VexiHistoryConfirmForgetAll"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Forget Everything must ask first")
        confirm.click()
        XCTAssertTrue(waitUntil { reopened.staticTexts.matching(identifier: "VexiHistoryItem").count == 0
                || reopened.staticTexts["VexiHistoryEmpty"].exists }, "Forget Everything must empty the history")
    }

    @MainActor
    func testHistoryNeverGoesToTheCloud() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch + ["--vexi-test-memory-folder", "--vexi-fake-cloud"])
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiHistoryToggle", in: settings).click()
        showSettingsTab("Chat", in: app)
        toggle("VexiCloudToggle", in: settings).click()
        let byID = settings.sheets.buttons["VexiCloudAcceptDisclosure"].firstMatch
        let accept = byID.waitForExistence(timeout: 2) ? byID : settings.sheets.buttons["I Understand, Turn On"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 5))
        accept.click()
        app.typeKey("w", modifierFlags: .command)

        send("what was I doing today", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("never goes to the cloud") },
                      "With cloud chat on, Nissling must refuse history questions")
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
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Dismisses any thought bubble first, as in the 5c tests, then opens the chat and sends.
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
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
