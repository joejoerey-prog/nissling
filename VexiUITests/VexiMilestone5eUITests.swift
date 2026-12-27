import CoreGraphics
import XCTest

// Milestone 5e: no comments while the screen is locked (R1), private windows in other
// languages count as excluded (R2), and an unchanged window isn't shown to the vision
// model twice (R3). The scripted session "locks" 3 seconds after watching
// starts and "unlocks" 8 seconds later; the comment rules run in seconds.
final class VexiMilestone5eUITests: XCTestCase {
    private let comment = "Fake comment: you've been staring at Xcode for ages."

    @MainActor
    func testNoCommentWhileTheScreenIsLockedThenOneAfterUnlocking() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-fake-activity", "--vexi-fake-session", "--vexi-fast-comments"])
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        toggle("VexiCommentsToggle", in: settings).click()

        showSettingsTab("Advanced", in: app)
        let lines = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
        XCTAssertTrue(waitUntil(timeout: 10) { self.texts(lines).contains { $0.contains("Away: screen locked.") } },
                      "The scripted lock must be logged")
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) { self.texts(lines).contains { $0.contains("waiting, the screen is locked") } },
                      "Comments must wait while the screen is locked")
        XCTAssertFalse(bubble.exists && bubble.label == comment, "No comment while locked")

        XCTAssertTrue(waitUntil(timeout: 15) { self.texts(lines).contains { $0.contains("Back (was: screen locked).") } },
                      "The scripted unlock must be logged")
        XCTAssertTrue(waitUntil(timeout: 20) { bubble.exists && bubble.label == self.comment },
                      "Comments must resume after unlocking")

        showSettingsTab("Watching", in: app)
        let items = settings.staticTexts.matching(identifier: "VexiAwarenessItem")
        XCTAssertTrue(texts(items).contains("Away (screen locked)"), "Time away must be listed in What Nissling Sees")
    }

    // Milestone 11b: the scripted secure input is on 3 seconds after watching starts and off 8 seconds later.
    @MainActor
    func testEyesShutWhileSecureInputIsOn() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-fake-activity", "--vexi-fake-secure-input"])
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()

        let companion = app.groups["VexiCompanion"].firstMatch
        showSettingsTab("Advanced", in: app)
        let lines = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
        XCTAssertTrue(waitUntil(timeout: 10) { companion.label == "Nissling companion, eyes shut while a password field is in use" },
                      "Nissling must shut its eyes while secure input is on")
        XCTAssertTrue(texts(lines).contains { $0.contains("Password field: paused.") })
        XCTAssertTrue(waitUntil(timeout: 20) { !companion.label.contains("eyes shut") },
                      "Nissling must open its eyes when secure input goes off")
        XCTAssertTrue(texts(lines).contains { $0.contains("Password field: resumed.") })
        XCTAssertFalse(texts(lines).contains { $0.contains("Away:") }, "A password field isn't being away")
    }

    @MainActor
    func testAFrenchPrivateWindowIsExcluded() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-fake-activity-private"])
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        // Start the scripted apps again from the beginning, now with titles on.
        chooseMenuItem("Pause Watching", in: app)
        chooseMenuItem("Resume Watching", in: app)
        let companion = app.groups["VexiCompanion"].firstMatch
        XCTAssertTrue(waitUntil { companion.label == "Nissling companion, eyes shut on an excluded window" },
                      "Nissling must shut its eyes on the private Firefox window")

        let items = settings.staticTexts.matching(identifier: "VexiAwarenessItem")
        XCTAssertTrue(waitUntil { items.count >= 3 }, "All three scripted apps must be listed")
        XCTAssertEqual(Set(texts(items)), ["TextEdit", "An excluded app", "Xcode"])
        let shownTitles = texts(settings.staticTexts.matching(identifier: "VexiAwarenessItemTitle"))
        XCTAssertFalse(shownTitles.contains { $0.contains("Actualités") }, "A private window's title must never be shown")
        showSettingsTab("Advanced", in: app)
        XCTAssertTrue(texts(settings.staticTexts.matching(identifier: "VexiDiagnosticsLine"))
            .contains { $0.contains("Excluded: the title says \u{201C}Navigation privée\u{201D}.") },
                      "Diagnostics must name the private-mode marker")
    }

    // R3: the fake reader always returns the same text and window, so after the first
    // comment (from the vision model) the next one is text-only on the chat model.
    @MainActor
    func testAnUnchangedWindowIsNotShownToTheVisionModelAgain() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-fake-activity-titles", "--vexi-fake-screen-text", "--vexi-fast-comments"])
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        let screen = toggle("VexiAwarenessScreenTextToggle", in: settings)
        XCTAssertTrue(waitUntil { screen.isEnabled })
        screen.click()
        let vision = toggle("VexiAwarenessVisionToggle", in: settings)
        XCTAssertTrue(waitUntil { vision.isEnabled })
        vision.click()
        toggle("VexiCommentsToggle", in: settings).click()

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 40) { bubble.exists && bubble.label.hasPrefix("Fake vision comment") },
                      "The first comment must come from the vision model")
        XCTAssertTrue(waitUntil(timeout: 40) { bubble.exists && bubble.label == self.comment },
                      "The next comment on the same window must be text only")
        showSettingsTab("Advanced", in: app)
        let lines = settings.staticTexts.matching(identifier: "VexiDiagnosticsLine")
        XCTAssertTrue(texts(lines).contains { $0.contains("unchanged since the last comment, picture not sent") },
                      "Diagnostics must say why the picture wasn't sent")
    }

    @MainActor
    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model"] + extra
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

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    // SwiftUI shows a Form toggle as a checkbox or a switch, depending on the style.
    @MainActor
    private func toggle(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        let checkbox = window.checkBoxes[identifier]
        return checkbox.waitForExistence(timeout: 2) ? checkbox : window.switches[identifier]
    }

    @MainActor
    private func texts(_ query: XCUIElementQuery) -> [String] {
        query.allElementsBoundByIndex.map { element in
            (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
        }
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
