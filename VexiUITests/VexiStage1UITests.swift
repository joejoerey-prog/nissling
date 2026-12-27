import XCTest
import CoreGraphics

final class VexiStage1UITests: XCTestCase {
    @MainActor
    func testMenuHideRestoreQuitAndRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Isolated, freshly reset preferences; the user's own settings are never touched.
        app.launchArguments = ["--vexi-test-preferences", "--vexi-reset-preferences"]
        app.launch()
        defer { app.terminate() }

        // NSPanel is exposed by AppKit as an accessibility Dialog.
        let panel = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "Companion must appear on launch")
        XCTAssertEqual(app.dialogs.count, 1)

        // NSStatusItem is exposed as StatusItem in Vexi's accessibility tree.
        let statusItem = app.statusItems["Nissling"].firstMatch
        func waitForMenuLayout(_ item: XCUIElement) {
            // Closed status menus can expose model items with zero-sized frames.
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                let frame = item.frame
                if frame.width > 0 && frame.height > 0 { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
            let frame = item.frame
            XCTAssertTrue(frame.width > 0 && frame.height > 0,
                          "Menu item must have a rendered frame")
        }

        func openStatusMenu() {
            // Reveal an auto-hidden menu bar without changing user preferences.
            // The Dock container is exposed as Other rather than Window.
            // Re-resolve its geometry before each hover, including while hidden.
            let screen = CGDisplayBounds(CGMainDisplayID())
            let dock = XCUIApplication(bundleIdentifier: "com.apple.dock")
            let anchor = dock.descendants(matching: .other).firstMatch
            guard anchor.waitForExistence(timeout: 5) else {
                XCTFail("Cannot find the Dock container for menu-bar reveal")
                return
            }
            // Retry nearby points on the left display wing for at most five seconds.
            let deadline = Date().addingTimeInterval(5)
            var horizontalOffset: CGFloat = 300
            var revealed = false
            while Date() < deadline {
                let target = CGPoint(x: screen.minX + horizontalOffset, y: screen.minY)
                let anchorFrame = anchor.frame
                guard target.x.isFinite, target.y.isFinite,
                      !anchorFrame.isEmpty, !anchorFrame.isInfinite, !anchorFrame.isNull,
                      anchorFrame.origin.x.isFinite, anchorFrame.origin.y.isFinite,
                      anchorFrame.width.isFinite, anchorFrame.height.isFinite else {
                    XCTFail("Cannot resolve a finite Dock container anchor for menu-bar reveal")
                    return
                }
                anchor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                    dx: target.x - anchorFrame.minX,
                    dy: target.y - anchorFrame.minY
                )).hover()
                let remaining = deadline.timeIntervalSinceNow
                if remaining > 0,
                   statusItem.waitForExistence(timeout: min(0.5, remaining)) {
                    revealed = true
                    break
                }
                horizontalOffset = horizontalOffset == 300 ? 320 : 300
            }
            guard revealed else {
                XCTFail("Nissling status item must remain accessible after bounded reveal retries")
                return
            }
            statusItem.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }

        for _ in 0..<10 {
            openStatusMenu()
            let hide = app.menuItems["Hide Nissling"]
            XCTAssertTrue(hide.waitForExistence(timeout: 3))
            waitForMenuLayout(hide)
            hide.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: panel)
            waitForExpectations(timeout: 5)

            openStatusMenu()
            let show = app.menuItems["Show Nissling"]
            XCTAssertTrue(show.waitForExistence(timeout: 3))
            waitForMenuLayout(show)
            show.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            XCTAssertTrue(panel.waitForExistence(timeout: 5))
            XCTAssertEqual(app.dialogs.count, 1, "Restoration must not create duplicate panels")
        }

        openStatusMenu()
        let hideBeforeQuit = app.menuItems["Hide Nissling"]
        XCTAssertTrue(hideBeforeQuit.waitForExistence(timeout: 3))
        waitForMenuLayout(hideBeforeQuit)
        hideBeforeQuit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        openStatusMenu()
        let quit = app.menuItems["Quit Nissling"]
        XCTAssertTrue(quit.waitForExistence(timeout: 3))
        waitForMenuLayout(quit)
        quit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))

        // Relaunch without resetting: Vexi quit while hidden, so it must stay hidden
        // until restored from the menu (Milestone 2 visibility persistence).
        app.launchArguments = ["--vexi-test-preferences"]
        app.launch()
        openStatusMenu()
        XCTAssertEqual(app.dialogs.count, 0, "Nissling must relaunch hidden after quitting while hidden")
        let showAfterRelaunch = app.menuItems["Show Nissling"]
        XCTAssertTrue(showAfterRelaunch.waitForExistence(timeout: 3))
        waitForMenuLayout(showAfterRelaunch)
        showAfterRelaunch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.dialogs.count, 1, "Restoration after relaunch must not create duplicate panels")
    }
}
