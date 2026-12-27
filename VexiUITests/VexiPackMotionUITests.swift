import XCTest

// Milestone 21b: the dachshund wanders like the egg (walking with a trot), stays clickable
// on its body, and does not stop the app. --vexi-fast-wander shortens the wait between
// walks to a few seconds. The look comes from a launch argument that only the isolated
// test preferences honour.
final class VexiPackMotionUITests: XCTestCase {
    @MainActor
    private func launchDachshund(fastWander: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-look", "dachshund"]
            + (fastWander ? ["--vexi-fast-wander"] : [])
        app.launch()
        return app
    }

    @MainActor
    func testTheDachshundWandersOnItsOwnLikeTheEgg() throws {
        continueAfterFailure = false
        let app = launchDachshund(fastWander: true)
        defer { app.terminate() }
        let companion = app.dialogs.firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10), "The dachshund must appear")
        let start = companion.frame
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline, abs(companion.frame.minX - start.minX) <= 10 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertGreaterThan(abs(companion.frame.minX - start.minX), 10, "The dachshund should wander with the switch on")
        XCTAssertEqual(companion.frame.minY, start.minY, accuracy: 1, "A wander only moves sideways")
        XCTAssertTrue(app.state == .runningBackground || app.state == .runningForeground, "Nissling must still be running")
    }

    @MainActor
    func testAClickOnTheDachshundsBodyOpensTheChat() throws {
        continueAfterFailure = false
        let app = launchDachshund(fastWander: false)
        defer { app.terminate() }
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10), "The dachshund must appear")
        // The middle of the body: the click starts a wag and opens the chat.
        companion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).click()
        XCTAssertTrue(app.textFields["VexiChatInput"].waitForExistence(timeout: 8),
                      "Clicking the dachshund's body must open the chat")
    }

    @MainActor
    func testTheEmptyCornerOfTheDachshundPanelIsNotClickable() throws {
        continueAfterFailure = false
        let app = launchDachshund(fastWander: false)
        defer { app.terminate() }
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10))
        // The top left corner of the panel is empty: a click there passes through.
        companion.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.04)).click()
        XCTAssertFalse(app.textFields["VexiChatInput"].waitForExistence(timeout: 3),
                       "A click on the empty corner must not open the chat")
    }

    // MARK: The tuxedo cat (Milestone 21c)

    @MainActor
    private func launchCat(fastWander: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-look", "cat"]
            + (fastWander ? ["--vexi-fast-wander"] : [])
        app.launch()
        return app
    }

    @MainActor
    func testTheCatWandersOnItsOwnLikeTheEgg() throws {
        continueAfterFailure = false
        let app = launchCat(fastWander: true)
        defer { app.terminate() }
        let companion = app.dialogs.firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10), "The cat must appear")
        let start = companion.frame
        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline, abs(companion.frame.minX - start.minX) <= 10 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTAssertGreaterThan(abs(companion.frame.minX - start.minX), 10, "The cat should wander with the switch on")
        XCTAssertEqual(companion.frame.minY, start.minY, accuracy: 1, "A wander only moves sideways")
        XCTAssertTrue(app.state == .runningBackground || app.state == .runningForeground, "Nissling must still be running")
    }

    @MainActor
    func testAClickOnTheCatsBodyOpensTheChat() throws {
        continueAfterFailure = false
        let app = launchCat(fastWander: false)
        defer { app.terminate() }
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10), "The cat must appear")
        companion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.63)).click()
        XCTAssertTrue(app.textFields["VexiChatInput"].waitForExistence(timeout: 8),
                      "Clicking the cat's body must open the chat")
    }

    @MainActor
    func testTheEmptyCornerOfTheCatPanelIsNotClickable() throws {
        continueAfterFailure = false
        let app = launchCat(fastWander: false)
        defer { app.terminate() }
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(companion.waitForExistence(timeout: 10))
        companion.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.04)).click()
        XCTAssertFalse(app.textFields["VexiChatInput"].waitForExistence(timeout: 3),
                       "A click on the empty corner must not open the chat")
    }
}
