import CoreGraphics
import XCTest

// Milestone 5f: noticing Screen Recording being turned off while watching. The scripted
// title source reports the permission as lost a few seconds after watching starts, so
// the test needs no real permission change.
final class VexiMilestone5fUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-titles", "--vexi-fake-lose-permission"]

    @MainActor
    func testLosingScreenRecordingIsSaidOnceInTheBubble() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 30) { bubble.exists && bubble.label.hasPrefix("Screen Recording was turned off") },
                      "Losing Screen Recording while watching must be said in the bubble")
        showSettingsTab("Advanced", in: app)
        let diagnostics = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
        XCTAssertTrue(waitUntil {
            diagnostics.allElementsBoundByIndex.map(self.label(of:)).contains { $0.contains("turned off while watching") }
        }, "The diagnostics log must record it")
        showSettingsTab("Watching", in: app)
        XCTAssertTrue(settings.staticTexts["VexiAwarenessTitlePermission"].waitForExistence(timeout: 10),
                      "Settings must show the missing-permission note")
    }

    // MARK: - Helpers

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        openVexiStatusMenu(in: app)
        let item = app.menuItems["Settings…"]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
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
