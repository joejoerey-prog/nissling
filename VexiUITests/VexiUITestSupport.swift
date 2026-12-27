import CoreGraphics
import XCTest

// Menu helpers for Milestone 3 onwards, copied from the Stage 1 harness's bounded
// reveal helper. The Stage 1 and Milestone 2 tests keep their own accepted copies;
// keep all three in step until a separately approved consolidation.
extension XCTestCase {
    // Closed status menus expose model items with zero-sized frames.
    @MainActor
    func waitForVexiMenuLayout(_ item: XCUIElement) {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let frame = item.frame
            if frame.width > 0 && frame.height > 0 { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let frame = item.frame
        XCTAssertTrue(frame.width > 0 && frame.height > 0, "Menu item must have a rendered frame")
    }

    // Reveals an auto-hidden menu bar without changing user preferences, then clicks
    // Vexi's status item.
    @MainActor
    func openVexiStatusMenu(in app: XCUIApplication) {
        let statusItem = app.statusItems["Nissling"].firstMatch
        let screen = CGDisplayBounds(CGMainDisplayID())
        let dock = XCUIApplication(bundleIdentifier: "com.apple.dock")
        let anchor = dock.descendants(matching: .other).firstMatch
        guard anchor.waitForExistence(timeout: 5) else {
            XCTFail("Cannot find the Dock container for menu-bar reveal")
            return
        }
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
}

// Settings is a toolbar-tab window: only the selected tab's controls exist, so a test
// picks the tab its control lives on first. Selection is awaited briefly, not asserted,
// because toolbar buttons don't always report it; the control waits that follow catch a miss.
extension XCTestCase {
    @MainActor
    func showSettingsTab(_ label: String, in app: XCUIApplication) {
        let tab = app.toolbars.buttons[label].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "Settings must have a \(label) tab")
        tab.click()
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline, !(tab.isSelected || (tab.value as? Int) == 1) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }
}
