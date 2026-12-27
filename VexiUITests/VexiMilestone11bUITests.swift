import CoreGraphics
import XCTest

// The Permissions page in Settings, with made-up statuses so the real permissions are never read.
final class VexiMilestone11bUITests: XCTestCase {
    @MainActor
    func testPermissionsPageShowsGrantedScreenRecordingAsUnused() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-permissions"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")

        openVexiStatusMenu(in: app)
        let item = app.menuItems["Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Privacy", in: app)

        let status = settings.staticTexts["VexiPermissionStatus-ScreenRecording"]
        for _ in 0..<30 where !status.exists { settings.scroll(byDeltaX: 0, deltaY: -400) }
        XCTAssertTrue(status.exists, "The Permissions section must be in Settings")
        XCTAssertEqual(status.value as? String ?? status.label, "Granted")
        XCTAssertTrue(settings.staticTexts["VexiPermissionWarning-ScreenRecording"].exists,
                      "Every switch is off, so the unused warning must show")
        XCTAssertTrue(settings.buttons["VexiPermissionOpen-ScreenRecording"].exists)
    }
}
