import CoreGraphics
import XCTest

final class VexiMilestone3UITests: XCTestCase {
    @MainActor
    func testPauseAndResumeAnimationPersistAcrossRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10),
                      "Companion must appear on a fresh launch")

        // Fresh launch: animation runs, so only Pause is available.
        assertAnimationMenu(paused: false, in: app)
        chooseMenuItem("Pause Animation", in: app)
        assertAnimationMenu(paused: true, in: app)

        // Pause is saved: Vexi relaunches paused.
        chooseMenuItem("Quit Nissling", in: app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launchArguments = ["--vexi-test-preferences"]
        app.launch()
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10))
        assertAnimationMenu(paused: true, in: app)

        // Resume restores the running state, and the panel is unaffected.
        chooseMenuItem("Resume Animation", in: app)
        assertAnimationMenu(paused: false, in: app)
        XCTAssertEqual(app.dialogs.count, 1, "Pause and Resume must not create duplicate panels")
    }

    // Opens the menu, checks which of Pause and Resume is enabled, then closes it.
    @MainActor
    private func assertAnimationMenu(paused: Bool, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        openVexiStatusMenu(in: app)
        let pause = app.menuItems["Pause Animation"]
        let resume = app.menuItems["Resume Animation"]
        XCTAssertTrue(pause.waitForExistence(timeout: 3), file: file, line: line)
        waitForVexiMenuLayout(pause)
        XCTAssertEqual(pause.isEnabled, !paused, "Pause Animation enabled state", file: file, line: line)
        XCTAssertEqual(resume.isEnabled, paused, "Resume Animation enabled state", file: file, line: line)
        app.typeKey(.escape, modifierFlags: [])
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
