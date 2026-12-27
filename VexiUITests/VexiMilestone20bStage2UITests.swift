import CoreGraphics
import XCTest

// Milestone 20b Stage 2: the "Memory tidy" section in Settings. The runner only exists in a test
// launch with --vexi-tidy-now, so the buttons and the status line are checked with it; the switch
// itself is checked across relaunches without it. The tidy needs the Mac to be plugged in and
// unlocked, so the click on "Tidy now" accepts either a finished run or a plain "Stopped early".
final class VexiMilestone20bStage2UITests: XCTestCase {
    private let fresh = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model", "--vexi-test-memory-folder"]
    private let kept = ["--vexi-test-preferences", "--vexi-fake-model", "--vexi-test-memory-folder"]
    private let tidyNow = "--vexi-tidy-now"

    @MainActor
    func testMemoryTidySectionShowsTheSwitchTheButtonsAndTheStatusLine() throws {
        continueAfterFailure = false
        let app = launch(fresh + [tidyNow])
        defer { app.terminate() }
        let settings = openSettings(in: app, tab: "Memory")

        let tidyToggle = toggle("VexiTidyToggle", in: settings)
        XCTAssertTrue(tidyToggle.waitForExistence(timeout: 5), "The tidy switch must be there")
        XCTAssertEqual(tidyToggle.value as? Int, 0, "Tidy is off by default")
        XCTAssertFalse(settings.buttons["VexiTidyNowButton"].firstMatch.exists, "No buttons while the switch is off")

        tidyToggle.click()
        XCTAssertTrue(waitUntil { tidyToggle.value as? Int == 1 }, "The tidy switch must turn on")
        let status = settings.staticTexts["VexiTidyStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "The status line must appear")
        XCTAssertTrue(label(of: status).hasPrefix("No tidy yet"), "Before a run the line says so: \(label(of: status))")
        let now = settings.buttons["VexiTidyNowButton"].firstMatch
        XCTAssertTrue(now.waitForExistence(timeout: 5), "Tidy now must be there")
        XCTAssertTrue(waitUntil { now.isEnabled }, "Tidy now must be usable")
        let lint = settings.buttons["VexiTidyOpenLintButton"].firstMatch
        XCTAssertTrue(lint.waitForExistence(timeout: 5), "Open lint file must be there")
        XCTAssertFalse(lint.isEnabled, "There is no lint file before the first run")

        now.click()
        XCTAssertTrue(waitUntil(timeout: 15) {
            let text = self.label(of: status)
            return text.hasPrefix("Last tidy") || text.contains("Stopped early")
        }, "Tidy now must report a result: \(label(of: status))")
        let result = label(of: status)
        XCTAssertFalse(result.contains("Fake"), "The line holds counts and fixed words only")
        if result.hasPrefix("Last tidy") {
            XCTAssertTrue(waitUntil { lint.isEnabled }, "A finished run writes Nissling/Lint.md, so the button can open it")
        }
    }

    @MainActor
    func testTheSwitchFollowsThePreferenceAcrossRelaunches() throws {
        continueAfterFailure = false
        for (turnOn, expected) in [(true, 1), (false, 0)] {
            let app = launch(turnOn ? fresh : kept)
            let settings = openSettings(in: app, tab: "Memory")
            let tidyToggle = toggle("VexiTidyToggle", in: settings)
            XCTAssertTrue(tidyToggle.waitForExistence(timeout: 5))
            XCTAssertEqual(tidyToggle.value as? Int, turnOn ? 0 : 1, "The saved value is shown on launch")
            tidyToggle.click()
            XCTAssertTrue(waitUntil { tidyToggle.value as? Int == expected }, "The switch must follow the click")
            app.terminate()

            let again = launch(kept)
            let settingsAgain = openSettings(in: again, tab: "Memory")
            let saved = toggle("VexiTidyToggle", in: settingsAgain)
            XCTAssertTrue(saved.waitForExistence(timeout: 5))
            XCTAssertEqual(saved.value as? Int, expected, "tidy.enabled must be saved as \(expected == 1 ? "on" : "off")")
            again.terminate()
        }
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
