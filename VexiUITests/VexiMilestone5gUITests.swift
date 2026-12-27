import CoreGraphics
import XCTest

// Milestone 5g: excluded website domains. The fake browser source reports Safari as
// allowed with its front tab on a made-up bank's sign-in page, and Brave as not asked
// yet, so no real browser or Automation prompt is involved. The 5b scripted apps play
// TextEdit, Safari and Xcode. Typed in lower case: XCUITest's typeText can drop shifted
// characters.
final class VexiMilestone5gUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-titles", "--vexi-fake-browser-url"]

    @MainActor
    func testNoDomainsByDefaultAndBrowsersShowTheirPermission() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Privacy")
        let field = settings.textFields["VexiAwarenessDomainField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(settings.staticTexts["VexiAwarenessDomain"].exists, "No domain is excluded by default")
        XCTAssertFalse(settings.buttons["VexiAwarenessAddDomain"].isEnabled, "Add needs a domain first")

        field.click()
        field.typeText("not a domain")
        XCTAssertFalse(settings.buttons["VexiAwarenessAddDomain"].isEnabled, "Something that isn't a domain can't be added")

        let statuses = settings.staticTexts.matching(identifier: "VexiAwarenessBrowserStatus")
        XCTAssertTrue(waitUntil { statuses.count == 2 }, "Safari and Brave (the installed fakes) must be listed")
        XCTAssertEqual(statuses.allElementsBoundByIndex.map(text(of:)), ["Allowed", "Not asked yet"])
        XCTAssertTrue(settings.buttons["VexiAwarenessAllowBrowser"].exists, "Brave must offer Allow…")
    }

    @MainActor
    func testATabOnAnExcludedDomainIsExcludedWithoutTitles() throws {
        continueAfterFailure = false
        let app = launch()
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Privacy")
        let field = settings.textFields["VexiAwarenessDomainField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText("www.examplebank.co.uk")
        settings.buttons["VexiAwarenessAddDomain"].click()
        let domain = settings.staticTexts["VexiAwarenessDomain"]
        XCTAssertTrue(domain.waitForExistence(timeout: 5))
        XCTAssertEqual(text(of: domain), "examplebank.co.uk", "The domain is stored without www.")

        // Titles stay off: the domain rule needs only the browser's answer.
        showSettingsTab("Watching", in: app)
        toggle("VexiAwarenessToggle", in: settings).click()
        chooseMenuItem("Pause Watching", in: app)
        chooseMenuItem("Resume Watching", in: app)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { bubble.exists && bubble.label.hasPrefix("Excluded window") },
                      "The bank's tab coming to the front must be announced in the bubble")

        let items = settings.staticTexts.matching(identifier: "VexiAwarenessItem")
        XCTAssertTrue(waitUntil(timeout: 10) { items.count >= 3 }, "All three scripted apps must be listed")
        XCTAssertEqual(Set(items.allElementsBoundByIndex.map(text(of:))), ["TextEdit", "An excluded app", "Xcode"],
                       "Safari on the bank's domain must count as excluded")

        showSettingsTab("Advanced", in: app)
        let diagnostics = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
            .allElementsBoundByIndex.map(text(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("Excluded: domain rule.") },
                      "Diagnostics must say a domain rule excluded it")
        XCTAssertFalse(diagnostics.contains { $0.localizedCaseInsensitiveContains("examplebank") },
                       "Diagnostics must never contain the address or the domain")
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
