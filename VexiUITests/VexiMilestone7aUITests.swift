import CoreGraphics
import XCTest

// Milestone 7a: unprompted comments in the thought bubble. The fake activity source
// settles on Xcode, the fake model always returns the same comment, and the comment
// rules run in seconds rather than minutes.
final class VexiMilestone7aUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity", "--vexi-fast-comments"]
    private let comment = "Fake comment: you've been staring at Xcode for ages."

    @MainActor
    func testCommentsAreOffByDefault() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        let toggle = toggle("VexiCommentsToggle", in: settings)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? Int, 0, "Comments must start off")
    }

    @MainActor
    func testACommentAppearsInTheBubbleAndCanBeMarkedLessLikeThis() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        toggle("VexiCommentsToggle", in: settings).click()

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 30) { bubble.exists && bubble.label == self.comment },
                      "Nissling must make a comment in the bubble once Xcode has settled")
        app.buttons["VexiBubbleLessLikeThis"].firstMatch.click()
        XCTAssertTrue(waitUntil { !bubble.exists }, "Less like this hides the comment")

        showSettingsTab("Advanced", in: app)
        let diagnostics = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
            .allElementsBoundByIndex.map(text(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("Comment: shown") }, "Diagnostics must log the comment")
        XCTAssertTrue(diagnostics.contains { $0.contains("less like this") }, "Diagnostics must log the feedback")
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

    // SwiftUI shows a Form toggle as a checkbox or a switch, depending on the style.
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
