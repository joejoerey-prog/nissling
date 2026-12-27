import CoreGraphics
import XCTest

// Running your own scripts from chat (Milestone 11c). The scripts are made-up ones in a
// temporary folder (--vexi-fake-tasks), so these never touch the user's real scripts.
final class VexiMilestone11cUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-tasks"]

    @MainActor
    func testRunShowsARowThenFinishesWithItsOutput() throws {
        continueAfterFailure = false
        let app = launchWithSwitchOn()
        defer { app.terminate() }

        send("run ok", in: app)
        XCTAssertTrue(app.buttons["VexiTaskRun"].waitForExistence(timeout: 10), "A task row with Run must appear")
        XCTAssertTrue(app.buttons["VexiTaskCancel"].exists)
        XCTAssertFalse(app.staticTexts["Finished"].exists, "Nothing runs until Run is pressed")

        app.buttons["VexiTaskRun"].click()
        XCTAssertTrue(app.staticTexts["Finished"].waitForExistence(timeout: 15))
        // Show Output, by its id.
        let show = app.buttons["VexiTaskOutput"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.click()
        let output = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'all good' OR value CONTAINS 'all good'")).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout: 5), "The output box must show what the script printed")
    }

    @MainActor
    func testFailingScriptShowsItsExitCodeAndError() throws {
        continueAfterFailure = false
        let app = launchWithSwitchOn()
        defer { app.terminate() }

        send("run fail", in: app)
        XCTAssertTrue(app.buttons["VexiTaskRun"].waitForExistence(timeout: 10))
        app.buttons["VexiTaskRun"].click()
        XCTAssertTrue(app.staticTexts["Failed (exit 3)"].waitForExistence(timeout: 15))
        let stderr = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'broke' OR value CONTAINS 'broke'")).firstMatch
        XCTAssertTrue(stderr.waitForExistence(timeout: 5), "The last error lines must show")
    }

    // MARK: Helpers

    @MainActor
    private func launchWithSwitchOn() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Helpers", in: app)
        let checkbox = settings.checkBoxes["VexiTasksToggle"]
        (checkbox.waitForExistence(timeout: 2) ? checkbox : settings.switches["VexiTasksToggle"]).click()
        app.typeKey("w", modifierFlags: .command)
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
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
}
