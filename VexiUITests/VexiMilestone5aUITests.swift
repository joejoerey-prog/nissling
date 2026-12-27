import CoreGraphics
import XCTest

// Milestone 5a: the thought bubble and awareness level 1 (which app is in front). The
// fake activity source plays TextEdit, then 1Password (excluded), then Xcode, so the
// tests never depend on what's really in front.
final class VexiMilestone5aUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences",
                               "--vexi-fake-model", "--vexi-fake-activity"]
    private let testBubbleText = "This is a test bubble."

    @MainActor
    func testWatchingIsOffByDefault() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        XCTAssertEqual(app.groups["VexiCompanion"].firstMatch.label, "Nissling companion", "No eye badge by default")
        let settings = openSettings(in: app, tab: "Watching")
        XCTAssertEqual(text(of: settings.staticTexts["VexiAwarenessStatus"]), "Off")
        XCTAssertTrue(settings.staticTexts["VexiAwarenessEmpty"].exists, "Nothing is seen while off")
    }

    @MainActor
    func testTestBubbleShowsAndDismisses() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        settings.buttons["VexiAwarenessTestBubble"].click()
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), "The test bubble must appear")
        XCTAssertTrue(bubble.label.hasPrefix(testBubbleText))
        app.buttons["VexiBubbleDismiss"].firstMatch.click()
        XCTAssertTrue(waitForDisappearance(of: bubble), "× must dismiss the bubble")
    }

    @MainActor
    func testClickingBubbleOpensChatWithTheComment() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        openSettings(in: app, tab: "Watching").buttons["VexiAwarenessTestBubble"].click()
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5))
        bubble.click()
        let reply = app.staticTexts["VexiChatReply"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "Clicking the bubble must open the chat")
        XCTAssertTrue(text(of: reply).hasPrefix(testBubbleText), "The comment must be Nissling's last message")
        XCTAssertFalse(bubble.exists, "The bubble hides when the chat opens")
    }

    @MainActor
    func testWatchingListsAppsHidesExcludedAndPauseForgets() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        clickToggle("VexiAwarenessToggle", in: settings)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 5), "Turning watching on must say so in the bubble")
        // The scripted 1Password follows a moment later, so the bubble may already have
        // moved on to the excluded-window notice.
        XCTAssertTrue(bubble.label.hasPrefix("Watching.") || bubble.label.hasPrefix("Excluded window"))
        XCTAssertTrue(waitUntil { bubble.label.hasPrefix("Excluded window") },
                      "An excluded app coming to the front must be announced in the bubble")
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(waitUntil { companion.label == "Nissling companion, eyes shut on an excluded window" },
                      "Nissling must shut its eyes while an excluded app is in front")
        XCTAssertTrue(waitUntil { companion.label == "Nissling companion, watching your work" },
                      "The eyes open again, with the eye badge, once Xcode is in front")
        XCTAssertEqual(text(of: settings.staticTexts["VexiAwarenessStatus"]), "Watching")

        let items = settings.staticTexts.matching(identifier: "VexiAwarenessItem")
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, items.count < 3 { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        let names = items.allElementsBoundByIndex.map(text(of:))
        XCTAssertEqual(Set(names), ["TextEdit", "An excluded app", "Xcode"])
        XCTAssertFalse(names.contains("1Password"), "An excluded app's name must never be recorded")

        chooseMenuItem("Pause Watching", in: app)
        XCTAssertTrue(waitForCount(of: items, toBe: 0), "Pausing must forget what Nissling saw")
        XCTAssertEqual(text(of: settings.staticTexts["VexiAwarenessStatus"]), "Paused")
        XCTAssertEqual(app.groups["VexiCompanion"].firstMatch.label, "Nissling companion", "No eye badge while paused")
        let notice = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.hasPrefix("Stopped watching."))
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
    @discardableResult
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // SwiftUI shows a Form toggle as a checkbox or a switch, depending on the style.
    @MainActor
    private func clickToggle(_ identifier: String, in window: XCUIElement) {
        let checkbox = window.checkBoxes[identifier]
        let toggle = checkbox.exists ? checkbox : window.switches[identifier]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
    }

    @MainActor
    private func text(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return condition()
    }

    @MainActor
    private func waitForDisappearance(of element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, element.exists { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return !element.exists
    }

    @MainActor
    private func waitForCount(of query: XCUIElementQuery, toBe count: Int, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, query.count != count { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        return query.count == count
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
