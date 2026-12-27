import CoreGraphics
import XCTest

// Milestone 5c: reading text on screen. The scripted apps end on Xcode ("Vexi.xcodeproj"),
// and the fake reader returns canned text with a fake password line, so the tests need no
// real Screen Recording, capture or recognition. "read my screen" is typed rather than
// "what's on my screen", because XCUITest's typeText can drop characters.
final class VexiMilestone5cUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-titles", "--vexi-fake-screen-text"]

    @MainActor
    func testScreenTextIsOffByDefault() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        let screen = toggle("VexiAwarenessScreenTextToggle", in: settings)
        XCTAssertTrue(screen.waitForExistence(timeout: 5))
        XCTAssertEqual(screen.value as? Int, 0, "Reading the screen must start off")
        XCTAssertFalse(screen.isEnabled, "It needs Watch My Work and window titles on first")
    }

    @MainActor
    func testAskingReadsTheFrontWindowAndShowsWhatWasRead() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = turnScreenTextOn(in: app)
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil { bubble.exists && bubble.label.hasPrefix("I can now read") },
                      "Turning it on must be announced in the bubble")
        XCTAssertTrue(settings.staticTexts["VexiScreenReadEmpty"].waitForExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        waitForXcodeInFront(app)

        send("read my screen", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "The local model must answer after reading")
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Fake reply to: read my screen") })

        let reopened = openSettings(in: app, tab: "Watching")
        let text = reopened.staticTexts["VexiScreenReadText"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), "Settings must show what was read")
        XCTAssertTrue(label(of: text).contains("Hello from the fake screen"))
        XCTAssertFalse(label(of: text).contains("hunter2"), "The secret filter must drop the password line")
        XCTAssertTrue(label(of: reopened.staticTexts["VexiScreenReadDropped"]).contains("1 line dropped"))
        showSettingsTab("Advanced", in: app)
        let diagnostics = reopened.staticTexts.matching(identifier: "VexiDiagnosticsLine")
            .allElementsBoundByIndex.map(label(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("Screen read for your question") })
        XCTAssertFalse(diagnostics.contains { $0.contains("fake screen") }, "Screen text must never be logged")

        showSettingsTab("Watching", in: app)
        reopened.buttons["VexiScreenReadClear"].click()
        XCTAssertTrue(reopened.staticTexts["VexiScreenReadEmpty"].waitForExistence(timeout: 5), "Clear must forget it")
    }

    // Summarise scope (1 December 2026): "summarise this" reads the fake selection, never logs it, and the local
    // model answers.
    @MainActor
    func testSummariseThisReadsTheSelectionAndLogsOnlyCounts() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch + ["--vexi-fake-focused-content"])
        defer { app.terminate() }

        let settings = turnScreenTextOn(in: app)
        XCTAssertTrue(settings.staticTexts["VexiScreenReadEmpty"].waitForExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        waitForXcodeInFront(app)

        send("summarise this", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "The local model must answer after reading")
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Fake reply to: summarise this") })

        let reopened = openSettings(in: app, tab: "Advanced")
        let diagnostics = reopened.staticTexts.matching(identifier: "VexiDiagnosticsLine")
            .allElementsBoundByIndex.map(label(of:))
        XCTAssertTrue(diagnostics.contains { $0.contains("Summary read:") })
        XCTAssertFalse(diagnostics.contains { $0.contains("quarterly") }, "Selected text must never be logged")
    }

    @MainActor
    func testNothingIsReadWhileWatchingIsPaused() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        turnScreenTextOn(in: app)
        app.typeKey("w", modifierFlags: .command)
        chooseMenuItem("Pause Watching", in: app)
        send("read my screen", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("not watching") }, "Nissling must say why it didn't read")

        let settings = openSettings(in: app, tab: "Watching")
        XCTAssertTrue(settings.staticTexts["VexiScreenReadEmpty"].waitForExistence(timeout: 5), "Nothing may be read")
    }

    @MainActor
    func testScreenTextNeverGoesToTheCloud() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch + ["--vexi-test-memory-folder", "--vexi-fake-cloud"])
        defer { app.terminate() }

        let settings = turnScreenTextOn(in: app)
        showSettingsTab("Chat", in: app)
        toggle("VexiCloudToggle", in: settings).click()
        let byID = settings.sheets.buttons["VexiCloudAcceptDisclosure"].firstMatch
        let accept = byID.waitForExistence(timeout: 2) ? byID : settings.sheets.buttons["I Understand, Turn On"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 5))
        accept.click()
        app.typeKey("w", modifierFlags: .command)
        waitForXcodeInFront(app)

        send("read my screen", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("never goes to the cloud") },
                      "With cloud chat on, Nissling must refuse to read")
        XCTAssertFalse(label(of: reply).contains("Fake cloud reply"), "Nothing may go to the cloud model")

        let reopened = openSettings(in: app, tab: "Watching")
        XCTAssertTrue(reopened.staticTexts["VexiScreenReadEmpty"].waitForExistence(timeout: 5), "Nothing may be read")
    }

    // MARK: - Helpers

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    // Watch My Work, then window titles, then Read Text on Screen.
    @discardableResult
    @MainActor
    private func turnScreenTextOn(in app: XCUIApplication) -> XCUIElement {
        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        let screen = toggle("VexiAwarenessScreenTextToggle", in: settings)
        XCTAssertTrue(waitUntil { screen.isEnabled }, "Read Text on Screen must be available once titles are on")
        screen.click()
        XCTAssertTrue(waitUntil { screen.value as? Int == 1 })
        return settings
    }

    // The scripted apps end on Xcode a couple of seconds after watching starts.
    @MainActor
    private func waitForXcodeInFront(_ app: XCUIApplication) {
        RunLoop.current.run(until: Date().addingTimeInterval(3))
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Opens the chat by clicking Vexi if it isn't open, then sends a message. Any thought
    // bubble (such as the "I can now read…" notice) is dismissed and waited out first:
    // otherwise XCTest's interruption handler can try to dismiss it mid-click and fail
    // when it vanishes (GitHub run 39675091605, attempt 2).
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        dismissBubble(in: app)
        let input = app.textFields["VexiChatInput"]
        if !input.exists {
            let centre = app.groups["VexiCompanion"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            centre.hover()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            centre.click()
            XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking Nissling must open the chat")
        }
        input.click()
        input.typeText(text + "\r")
    }

    @MainActor
    private func dismissBubble(in app: XCUIApplication) {
        let dismiss = app.buttons["VexiBubbleDismiss"].firstMatch
        if dismiss.exists, dismiss.isHittable { dismiss.click() }
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { !bubble.exists }, "The thought bubble must be gone before opening the chat")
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
    private func label(of element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return condition()
    }
}
