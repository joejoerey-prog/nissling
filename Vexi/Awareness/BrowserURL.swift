import AppKit
import CoreServices

// Milestone 5g: the front tab's address, asked of a supported browser through Apple
// Events, only to check it against the user's excluded website domains. Only the URL is
// asked for; no script ever runs inside a web page. The address is used once and never
// stored or logged. macOS asks the user once per browser ("Vexi wants to control
// Safari"); until it's allowed, or if it's refused, that browser falls back to title rules.
struct SupportedBrowser: Identifiable, Equatable, Sendable {
    let bundleID: String
    let name: String
    // The AppleScript property chain to the front tab, which differs between Safari and
    // the Chromium-based browsers.
    let tabReference: String

    var id: String { bundleID }

    // Safari and Brave were checked in the 22 October 2026 spike; Chrome and Arc use the
    // same dictionary terms as Brave but weren't installed to try. The list must match
    // the apple-events exception in Vexi.entitlements.
    static let all = [
        SupportedBrowser(bundleID: "com.apple.Safari", name: "Safari", tabReference: "current tab of front window"),
        SupportedBrowser(bundleID: "com.brave.Browser", name: "Brave", tabReference: "active tab of front window"),
        SupportedBrowser(bundleID: "com.google.Chrome", name: "Chrome", tabReference: "active tab of front window"),
        SupportedBrowser(bundleID: "company.thebrowser.Browser", name: "Arc", tabReference: "active tab of front window"),
    ]

    static func named(_ bundleID: String) -> SupportedBrowser? {
        all.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

// What macOS says about Vexi sending Apple Events to a browser.
enum BrowserAccess: Equatable, Sendable {
    case allowed
    case refused
    case notAsked
    case notRunning
    case unknown

    init(status: OSStatus) {
        switch status {
        case noErr: self = .allowed
        case OSStatus(errAEEventNotPermitted): self = .refused
        case OSStatus(errAEEventWouldRequireUserConsent): self = .notAsked
        case OSStatus(procNotFound): self = .notRunning
        default: self = .unknown
        }
    }
}

@MainActor
protocol BrowserURLSource: AnyObject {
    func isInstalled(_ browser: SupportedBrowser) -> Bool
    // Never shows a prompt.
    func access(to browser: SupportedBrowser) -> BrowserAccess
    // Shows macOS's prompt if it hasn't been answered; the browser must be running.
    func requestAccess(to browser: SupportedBrowser) async -> BrowserAccess
    // The front tab's URL, or nil if there's no window or the browser didn't answer in time.
    // `refused` is set when macOS turned the request down.
    func frontTabURL(of browser: SupportedBrowser, refused: inout Bool) -> String?
}

@MainActor
final class AppleEventsBrowserURLSource: BrowserURLSource {
    // The spike's answers took 37–61 ms once allowed; a slow browser is skipped this time.
    static let timeoutSeconds = 2
    private var scripts: [String: NSAppleScript] = [:]

    func isInstalled(_ browser: SupportedBrowser) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID) != nil
    }

    func access(to browser: SupportedBrowser) -> BrowserAccess {
        Self.determine(browser.bundleID, ask: false)
    }

    func requestAccess(to browser: SupportedBrowser) async -> BrowserAccess {
        // It waits for the user to answer the prompt, so it runs off the main thread.
        let id = browser.bundleID
        return await Task.detached { Self.determine(id, ask: true) }.value
    }

    func frontTabURL(of browser: SupportedBrowser, refused: inout Bool) -> String? {
        // A browser that isn't running is never launched by asking.
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).isEmpty,
              let script = script(for: browser) else { return nil }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let number = error?[NSAppleScript.errorNumber] as? Int {
            refused = number == Int(errAEEventNotPermitted)
            return nil
        }
        return result.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func script(for browser: SupportedBrowser) -> NSAppleScript? {
        if let script = scripts[browser.bundleID] { return script }
        let source = """
            tell application id "\(browser.bundleID)"
              with timeout of \(Self.timeoutSeconds) seconds
                if (count of windows) is 0 then return ""
                return URL of \(browser.tabReference)
              end timeout
            end tell
            """
        guard let script = NSAppleScript(source: source) else { return nil }
        scripts[browser.bundleID] = script
        return script
    }

    nonisolated private static func determine(_ bundleID: String, ask: Bool) -> BrowserAccess {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
        guard let desc = target.aeDesc else { return .unknown }
        return BrowserAccess(status: AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask))
    }
}

// For UI tests: Safari is installed and allowed, its front tab is on a made-up bank's
// sign-in page; Brave is installed but not asked yet. Nothing is sent to a real browser.
@MainActor
final class ScriptedBrowserURLSource: BrowserURLSource {
    static let launchArgument = "--vexi-fake-browser-url"
    static let safariURL = "https://secure.examplebank.co.uk/login"

    func isInstalled(_ browser: SupportedBrowser) -> Bool {
        ["com.apple.Safari", "com.brave.Browser"].contains(browser.bundleID)
    }

    func access(to browser: SupportedBrowser) -> BrowserAccess {
        browser.bundleID == "com.apple.Safari" ? .allowed : .notAsked
    }

    func requestAccess(to browser: SupportedBrowser) async -> BrowserAccess {
        access(to: browser)
    }

    func frontTabURL(of browser: SupportedBrowser, refused: inout Bool) -> String? {
        browser.bundleID == "com.apple.Safari" ? Self.safariURL : nil
    }
}
