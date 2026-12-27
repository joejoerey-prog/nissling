import CoreGraphics
import XCTest

// Milestone 5d: a local vision model sees the front window's picture. The fake reader
// gives a stand-in picture and the fake model has a "fake-vision" model that answers
// differently when a picture arrives, so the tests need no capture, Ollama or vision model.
final class VexiMilestone5dUITests: XCTestCase {
    private let freshLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                               "--vexi-fake-activity-titles", "--vexi-fake-screen-text"]

    @MainActor
    func testVisionIsOffByDefaultAndNeedsScreenText() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        let vision = toggle("VexiAwarenessVisionToggle", in: settings)
        XCTAssertTrue(vision.waitForExistence(timeout: 5))
        XCTAssertEqual(vision.value as? Int, 0, "The vision model must start off")
        XCTAssertFalse(vision.isEnabled, "It needs Read Text on Screen on first")
    }

    @MainActor
    func testAskingSendsThePictureToTheVisionModel() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch)
        defer { app.terminate() }

        turnVisionOn(in: app)
        app.typeKey("w", modifierFlags: .command)
        RunLoop.current.run(until: Date().addingTimeInterval(3))

        send("read my screen", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 10) { self.label(of: reply).contains("Fake vision reply to: read my screen") },
                      "The vision model must answer when a picture is taken")

        let settings = openSettings(in: app, tab: "Watching")
        XCTAssertTrue(settings.staticTexts["VexiScreenReadPicture"].waitForExistence(timeout: 5),
                      "Last Screen Read must say a picture was shown to the vision model")
    }

    @MainActor
    func testCommentsUseThePictureToo() throws {
        continueAfterFailure = false
        let app = launch(freshLaunch + ["--vexi-fast-comments"])
        defer { app.terminate() }

        let settings = turnVisionOn(in: app)
        toggle("VexiCommentsToggle", in: settings).click()
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 40) { bubble.exists && bubble.label.hasPrefix("Fake vision comment") },
                      "A comment must come from the vision model once Xcode has settled")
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

    // Watch My Work, window titles, Read Text on Screen, then the vision model.
    @discardableResult
    @MainActor
    private func turnVisionOn(in app: XCUIApplication) -> XCUIElement {
        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        let screen = toggle("VexiAwarenessScreenTextToggle", in: settings)
        XCTAssertTrue(waitUntil { screen.isEnabled })
        screen.click()
        let vision = toggle("VexiAwarenessVisionToggle", in: settings)
        XCTAssertTrue(waitUntil { vision.isEnabled }, "The vision switch must be available once screen text is on")
        vision.click()
        XCTAssertTrue(waitUntil { vision.value as? Int == 1 })
        return settings
    }

    @MainActor
    private func openSettings(in app: XCUIApplication, tab: String) -> XCUIElement {
        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab(tab, in: app)
        return settings
    }

    // Waits out any thought bubble, then opens the chat by clicking Vexi if it isn't open
    // and sends a message. It doesn't click the bubble's ×: a notice hides itself after 12
    // seconds (20 with the pointer over it), and a click landing as it hides failed the test
    // (23 October 2026).
    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 25) { !bubble.exists }, "The thought bubble must be gone before opening the chat")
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
