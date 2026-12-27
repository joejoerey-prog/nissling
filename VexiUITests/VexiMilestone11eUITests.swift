import CoreGraphics
import XCTest

// Milestone 11e: reading a QR code on screen and quick notes. The fake screen reader returns
// a canned QR link, and the fake activity scripts end on Xcode, so no real capture is needed.
// Export and import use save and open panels, so they are not UI-tested.
final class VexiMilestone11eUITests: XCTestCase {
    private let qrLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                            "--vexi-fake-activity-titles", "--vexi-fake-screen-text"]
    private let noteLaunch = ["--vexi-test-preferences", "--vexi-reset-preferences", "--vexi-fake-model",
                              "--vexi-test-memory-folder"]

    @MainActor
    func testQRCodeLinkIsShownNotOpened() throws {
        continueAfterFailure = false
        let app = launch(qrLaunch)
        defer { app.terminate() }

        let settings = openSettings(in: app, tab: "Watching")
        toggle("VexiAwarenessToggle", in: settings).click()
        let titles = toggle("VexiAwarenessTitlesToggle", in: settings)
        XCTAssertTrue(waitUntil { titles.isEnabled })
        titles.click()
        let screen = toggle("VexiAwarenessScreenTextToggle", in: settings)
        XCTAssertTrue(waitUntil { screen.isEnabled })
        screen.click()
        XCTAssertTrue(waitUntil { screen.value as? Int == 1 })
        app.typeKey("w", modifierFlags: .command)
        RunLoop.current.run(until: Date().addingTimeInterval(3))  // scripted apps end on Xcode

        send("read the QR code", in: app)
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("https://example.com/vexi-fake-qr") })
        XCTAssertTrue(label(of: reply).contains("I won't open it"))
    }

    @MainActor
    func testQuickNoteGoesToInbox() throws {
        continueAfterFailure = false
        let app = launch(noteLaunch)
        defer { app.terminate() }

        // Pasted, not typed: XCUITest's typeText can drop the colon.
        chooseMenuItem("Talk to Nissling", in: app)
        let input = app.textFields["VexiChatInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5), "Talk to Nissling must open the chat")
        input.click()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("note: buy milk", forType: .string)
        input.typeKey("v", modifierFlags: .command)
        input.typeKey(.return, modifierFlags: [])
        let reply = app.staticTexts["VexiChatReply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { self.label(of: reply).contains("Noted in Inbox.md") })

        // The app isn't sandboxed, so the test folder is under the real Application Support.
        let home = URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir))
        let inbox = home.appending(path: "Library/Application Support/VexiTestMemory/Nissling/Inbox.md")
        let text = (try? String(contentsOf: inbox, encoding: .utf8)) ?? ""
        XCTAssertTrue(text.contains("buy milk"), "The note must be in Inbox.md")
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
    private func send(_ text: String, in app: XCUIApplication) {
        let dismiss = app.buttons["VexiBubbleDismiss"].firstMatch
        if dismiss.exists, dismiss.isHittable { dismiss.click() }
        let bubble = app.buttons["VexiBubbleText"].firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { !bubble.exists }, "The thought bubble must be gone before opening the chat")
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
