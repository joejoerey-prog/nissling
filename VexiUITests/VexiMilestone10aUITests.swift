import XCTest

// Milestone 10a: with the weather switch on and a place saved, a weather line appears
// in the bubble. The fake source gives canned rain and never touches the network, and
// --vexi-fast-weather checks every second at any hour.
final class VexiMilestone10aUITests: XCTestCase {
    @MainActor
    func testTheWeatherIsOffByDefaultThenShowsInTheBubble() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-weather",
                               "--vexi-fast-weather"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")

        let settings = openSettings(in: app, tab: "Helpers")
        let toggle = toggle("VexiWeatherToggle", in: settings)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? Int, 0, "The weather must start off")

        let place = settings.textFields["VexiWeatherPlace"]
        place.click()
        place.typeText("Leeds")
        settings.buttons["VexiWeatherSave"].click()
        XCTAssertTrue(settings.staticTexts["VexiWeatherFound"].waitForExistence(timeout: 5), "The place must be found")
        toggle.click()

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 20) { bubble.exists && bubble.label.hasPrefix("Leeds: 9°C, rain, wind 20 km/h.") },
                      "A weather line must appear in the bubble")
    }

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

    @MainActor
    private func toggle(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        let checkbox = window.checkBoxes[identifier]
        return checkbox.waitForExistence(timeout: 2) ? checkbox : window.switches[identifier]
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
