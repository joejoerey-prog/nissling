import CoreGraphics
import XCTest

// Milestone 20c F3: the once-a-day "Anything worth keeping from today?" bubble. The test flag
// --vexi-ask-now makes the clock 19:00 and the wake-up every 2 seconds; every other rule is the real
// one (switch on, memory folder, not asked today). Fakes only: no model, no cloud.
final class VexiMilestone20cF3UITests: XCTestCase {
    private let fresh = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                         "--vexi-test-memory-folder", "--vexi-ask-now"]
    private let kept = ["--vexi-test-preferences", "--vexi-fake-model", "--vexi-test-memory-folder",
                        "--vexi-ask-now"]
    private let line = "Anything worth keeping from today?"

    @MainActor
    func testTheQuestionIsOffByDefaultThenAsksOnceAndTheAnswerGoesToTheInbox() throws {
        continueAfterFailure = false
        let app = launch(fresh)
        defer { app.terminate() }

        // Off by default: several wake-ups pass and no bubble shows.
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        XCTAssertFalse(app.buttons["VexiBubbleText"].firstMatch.exists, "No question while the switch is off")

        let settings = openSettings(in: app, tab: "Memory")
        let ask = toggle("VexiAskDailyToggle", in: settings)
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "The daily question switch must be there")
        XCTAssertEqual(ask.value as? Int, 0, "Off by default")
        ask.click()
        XCTAssertTrue(waitUntil { ask.value as? Int == 1 }, "The switch must turn on")
        app.typeKey("w", modifierFlags: .command)

        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(bubble.waitForExistence(timeout: 15), "The question must show once the switch is on")
        XCTAssertTrue(waitUntil { self.label(of: bubble).contains(self.line) }, "The fixed line: \(label(of: bubble))")
        bubble.click()

        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Clicking the question must open the chat")
        XCTAssertTrue(waitUntil { (input.value as? String) == "note: " }, "The box starts with note: ; it holds \(String(describing: input.value))")
        XCTAssertFalse(app.staticTexts["VexiChatReply"].firstMatch.exists, "The question adds no message")

        input.click()
        input.typeKey(.end, modifierFlags: [])
        input.typeText("tell the dentist about Friday")
        input.typeKey(.return, modifierFlags: [])
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Noted in Inbox.md") })

        // The app isn't sandboxed, so the test folder is under the real Application Support.
        let home = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        let inbox = home.appending(path: "Library/Application Support/VexiTestMemory/Nissling/Inbox.md")
        let text = (try? String(contentsOf: inbox, encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("tell the dentist about Friday"), "The answer must be in Inbox.md")
        app.terminate()

        // Never twice a day: a relaunch the same day, switch still on, asks nothing.
        let again = launch(kept)
        defer { again.terminate() }
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        XCTAssertFalse(again.buttons["VexiBubbleText"].firstMatch.exists, "The day was already asked")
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
