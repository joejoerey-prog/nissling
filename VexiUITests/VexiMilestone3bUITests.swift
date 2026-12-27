import XCTest

// Milestone 3b, step 2: Vexi wanders by itself, and the Let Vexi Wander switch stops it.
// --vexi-fast-wander shortens the wait between walks to a few seconds.
final class VexiMilestone3bUITests: XCTestCase {
    @MainActor
    func testVexiWandersAndTheSwitchStopsIt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fast-wander"]
        app.launch()
        defer { app.terminate() }
        let companion = app.dialogs.firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10), "Companion must appear on a fresh launch")

        // On by default: within a few seconds Vexi walks sideways, at the same height.
        let start = companion.frame
        XCTAssertTrue(waitUntil(timeout: 20) { abs(companion.frame.minX - start.minX) > 10 },
                      "Nissling should wander with the switch on")
        XCTAssertEqual(companion.frame.minY, start.minY, accuracy: 1, "A wander only moves sideways")

        // Switched off, it stops and stays put.
        chooseMenuItem("Let Nissling Wander", in: app)
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        let stopped = companion.frame
        RunLoop.current.run(until: Date().addingTimeInterval(10))
        XCTAssertEqual(companion.frame.minX, stopped.minX, accuracy: 1, "Nissling must not wander with the switch off")
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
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
