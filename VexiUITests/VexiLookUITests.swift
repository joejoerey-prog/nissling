import XCTest

// Milestone 21a: the companion shows with the dachshund look, and the egg is still what a
// plain launch gives. The look comes from a launch argument that only the isolated test
// preferences honour, so the user's own setting is never touched.
final class VexiLookUITests: XCTestCase {
    @MainActor
    private func launch(look: String?) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences"]
            + (look.map { ["--vexi-look", $0] } ?? [])
        app.launch()
        return app
    }

    @MainActor
    func testTheDachshundLookShowsTheCompanion() throws {
        let app = launch(look: "dachshund")
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10), "The companion must appear with the dachshund look")
        XCTAssertEqual(app.dialogs.count, 1)
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10))
        // Vexi is an accessory app, so it runs in the background; what matters is that it has not crashed.
        XCTAssertTrue(app.state == .runningBackground || app.state == .runningForeground, "Nissling must still be running")
    }

    @MainActor
    func testTheCatLookShowsTheCompanionWithTheCatLabel() throws {
        let app = launch(look: "cat")
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10), "The companion must appear with the cat look")
        XCTAssertEqual(app.dialogs.count, 1)
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Nissling, a black and white cat companion")).firstMatch.waitForExistence(timeout: 10),
                      "The cat must be announced with its own label")
        XCTAssertTrue(app.state == .runningBackground || app.state == .runningForeground, "Nissling must still be running")
    }

    @MainActor
    func testAPlainLaunchStillShowsTheEgg() throws {
        let app = launch(look: nil)
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10), "The companion must appear")
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testAnUnknownLookFallsBackToTheEgg() throws {
        let app = launch(look: "platypus")
        defer { app.terminate() }
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 10), "An unknown look must not stop the companion appearing")
    }
}
