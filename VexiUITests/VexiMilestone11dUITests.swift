import CoreGraphics
import XCTest

// Milestone 11d: Mac health and keep awake. The fake health source reports 5 GB free disk
// and the fake power assertion never holds a real one, so nothing here touches the Mac.
// Typed text is lower case: typeText drops shifted characters.
final class VexiMilestone11dUITests: XCTestCase {
    @MainActor
    func testHealthSwitchOnShowsTheDiskLineInTheBubble() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                          "--vexi-fake-health"])
        defer { app.terminate() }

        chooseMenuItem("Settings…", in: app)
        let settings = app.windows["Nissling Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        showSettingsTab("Helpers", in: app)
        let checkbox = settings.checkBoxes["VexiHealthToggle"]
        let toggle = checkbox.waitForExistence(timeout: 2) ? checkbox : settings.switches["VexiHealthToggle"]
        XCTAssertEqual(toggle.value as? Int, 0, "Health jabs must start off")
        toggle.click()
        app.typeKey("w", modifierFlags: .command)

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 20) { bubble.exists && bubble.label.contains("GB left") },
                      "Nissling must warn about the low disk")
    }

    @MainActor
    func testKeepAwakeStartsAndStopsFromChat() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                          "--vexi-fake-keep-awake"])
        defer { app.terminate() }

        send("keep my mac awake for 2 hours", in: app)
        let started = reply(containing: "Keeping your Mac awake until", in: app)
        XCTAssertTrue(started.waitForExistence(timeout: 10))
        XCTAssertTrue(reply(containing: "clamshell", in: app).exists, "The reply must mention the lid limit")

        send("stop keeping my mac awake", in: app)
        XCTAssertTrue(reply(containing: "Your Mac can sleep again", in: app).waitForExistence(timeout: 10))
    }

    @MainActor
    func testKeepAwakeAnswerToHowLongIsRead() throws {
        continueAfterFailure = false
        let app = launch(["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                          "--vexi-fake-keep-awake"])
        defer { app.terminate() }

        send("keep my mac awake", in: app)
        XCTAssertTrue(reply(containing: "For how long?", in: app).waitForExistence(timeout: 10))

        send("5 minuets", in: app)
        XCTAssertTrue(reply(containing: "Keeping your Mac awake until", in: app).waitForExistence(timeout: 10))
    }

    // MARK: Helpers

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.groups["VexiCompanion"].firstMatch.waitForExistence(timeout: 10), "Companion must appear")
        return app
    }

    @MainActor
    private func send(_ text: String, in app: XCUIApplication) {
        let input = app.textFields["VexiChatInput"]
        if !input.exists { chooseMenuItem("Talk to Nissling", in: app) }
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
        input.click()
        input.typeText(text + "\r")
    }

    @MainActor
    private func reply(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == 'VexiChatReply' AND (label CONTAINS %@ OR value CONTAINS %@)", text, text)).firstMatch
    }

    @MainActor
    private func chooseMenuItem(_ title: String, in app: XCUIApplication) {
        openVexiStatusMenu(in: app)
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        waitForVexiMenuLayout(item)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }
}
