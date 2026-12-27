import XCTest

// Milestone 7d: a comment while hopping between many apps, and a comment that times out
// unseen leaving a cyan dot on Vexi. The fake activity hops between nine apps, the fake
// model always returns the same comment, and the comment rules (and a comment's time on
// screen) run in seconds rather than minutes.
final class VexiMilestone7dUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-hopping", "--vexi-fast-comments"]
    private let comment = "Fake comment: you've been staring at Xcode for ages."

    @MainActor
    func testHoppingBetweenManyAppsGetsAComment() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        toggle("VexiCommentsToggle", in: settings).click()

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 30) { bubble.exists && bubble.label == self.comment },
                      "Nissling must comment while the user hops between many apps")
        showSettingsTab("Advanced", in: app)
        let diagnostics = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
            .allElementsBoundByIndex.map(text(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("Comment: asking the model for") && $0.contains("(hopping)") },
                      "Diagnostics must say hopping allowed the comment")
    }

    @MainActor
    func testAMissedCommentLeavesADotAndAClickOpensTheChatWithIt() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        toggle("VexiCommentsToggle", in: settings).click()

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 30) { bubble.exists && bubble.label == self.comment },
                      "Nissling must make a comment")
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 20) { companion.label.contains("missed a comment") },
                      "A comment that times out unseen must leave the dot")

        companion.click()
        let reply = app.staticTexts["VexiChatReply"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        XCTAssertTrue(text(of: reply).hasPrefix(comment), "The missed comment must be Nissling's last message")
        XCTAssertTrue(waitUntil { !companion.label.contains("missed a comment") }, "The dot goes once it's opened")
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = freshLaunch
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10),
                      "Companion must appear")
        return app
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
    private func text(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
