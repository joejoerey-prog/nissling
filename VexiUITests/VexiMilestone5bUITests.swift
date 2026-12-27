import CoreGraphics
import XCTest

// Milestone 5b: window titles and the excluded-title-word rule. The fake sources play
// TextEdit ("Notes.txt"), Safari ("Big Bank – Sign in") and Xcode ("Vexi.xcodeproj"), and
// report Screen Recording as allowed, so the tests need no real permission. The title
// word is typed in lower case: XCUITest's typeText can drop shifted characters.
final class VexiMilestone5bUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences",
                               "--vexi-fake-model", "--vexi-fake-activity-titles"]

    @MainActor
    func testWindowTitlesAreOffByDefault() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(titles.waitForExistence(timeout: 5))
        XCTAssertEqual(titles.value as? Int, 0, "Window titles must start off")
        XCTAssertFalse(titles.isEnabled, "Titles need Watch My Work on first")
        XCTAssertFalse(settings.staticTexts["VexiAwarenessTitlePermission"].exists)
    }

    @MainActor
    func testTitlesAreShownAndATitleWordExcludesTheWindow() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Privacy")
        let field = settings.textFields["VexiAwarenessTitleWordField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("big bank")
        settings.buttons["VexiAwarenessAddTitleWord"].click()
        XCTAssertTrue(settings.staticTexts["VexiAwarenessTitleWord"].waitForExistence(timeout: 5))

        showSettingsTab("Watching", in: app)
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        // Start the scripted apps again from the beginning, now with titles on.
        chooseMenuItem("Pause Watching", in: app)
        chooseMenuItem("Resume Watching", in: app)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil { bubble.exists && bubble.label.hasPrefix("Excluded window") },
                      "The bank page coming to the front must be announced in the bubble")
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(waitUntil { companion.label == "Nissling companion, eyes shut on an excluded window" },
                      "Nissling must shut its eyes on the bank page")

        let items = settings.staticTexts.matching(identifier: "VexiAwarenessItem")
        XCTAssertTrue(waitUntil { items.count >= 3 }, "All three scripted apps must be listed")
        XCTAssertEqual(Set(items.allElementsBoundByIndex.map(text(of:))), ["TextEdit", "An excluded app", "Xcode"],
                       "Safari on the bank page must count as excluded")
        let shownTitles = settings.staticTexts.matching(identifier: "VexiAwarenessItemTitle")
            .allElementsBoundByIndex.map(text(of:))
        XCTAssertEqual(Set(shownTitles), ["Notes.txt", "Vexi.xcodeproj"])
        XCTAssertFalse(shownTitles.contains { $0.contains("Bank") }, "An excluded window's title must never be shown")

        showSettingsTab("Advanced", in: app)
        let diagnostics = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
            .allElementsBoundByIndex.map(text(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("Excluded: the title contains your word") },
                      "Diagnostics must say why the bank page was excluded")
        XCTAssertFalse(diagnostics.contains { $0.contains("Sign in") }, "Diagnostics must never contain a title")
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
        chooseMenuItem("Settings…", in: app)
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
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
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
