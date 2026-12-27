import AppKit
import Observation

// Awareness level 1: which app is in front, from NSWorkspace notifications. Level 2, when
// switched on: the front window's title from the window list, which needs Screen
// Recording permission; titles are re-read every few seconds, since there's no change
// notification for them. Level 3 (Milestone 5c), when switched on: the words in the front
// window, read only when a comment or a chat question asks, never on a timer, and kept in
// memory only. It runs only while Watch My
// Work is on, not paused, and Vexi is visible; whenever it stops, everything it saw is
// forgotten. While the screen is locked or the Mac sleeps (Milestone 5e), it records only
// that the user is away, and nothing is read or commented on. With website domains
// listed (5g), a supported browser in front is asked for its front tab's address at the
// same moments, and a tab on one of those domains counts as excluded.
@MainActor
@Observable
final class ActivityMonitor {
    static let fakeActivityArgument = "--vexi-fake-activity"
    static let fakeTitlesArgument = "--vexi-fake-activity-titles"
    static let fakePrivateArgument = "--vexi-fake-activity-private"
    // Milestone 7d: nine apps in turn, over and over, so the comment rules see hopping.
    static let fakeHoppingArgument = "--vexi-fake-activity-hopping"
    static let titleInterval: Duration = .seconds(5)
    static let watchingNotice = "Watching. I can see which app is in front. Nothing else, and none of it is saved."
    static let pausedNotice = "Stopped watching. I've forgotten what I saw."
    // Said when an excluded app or window comes to the front, so you can see Vexi
    // honouring it without opening Settings. Truthful either way: Vexi records only that
    // something excluded is in front.
    static let excludedNotice = "Excluded window. Eyes shut, I'm not looking at this one. Shout when you're done."
    static let excludedNoticePlain = "Excluded window: I'm not watching this one."
    static let excludedNoticeGap: TimeInterval = 10
    static let permissionLostNotice = "Screen Recording was turned off, so I'm back to app names only. Turn it on again in Privacy & Security if you want titles."
    static let permissionLostNoticePlain = "Screen Recording was turned off, so Nissling sees app names only."
    static let screenTextNotice = "I can now read the words in your front window, but only just before a comment or when you ask. Nothing's sent anywhere, and nothing's saved unless you ask me to save a page."

    private(set) var log = ActivityLog()
    private(set) var diagnostics = AwarenessDiagnostics()
    private(set) var isPaused = false
    private(set) var isCompanionVisible = false
    // Read Window Titles is on but macOS hasn't allowed Screen Recording yet.
    private(set) var needsTitlePermission = false
    // The last read of the front window's text, for Settings; memory only, never logged.
    private(set) var lastScreenRead: ScreenRead?
    // Why the user counts as away, while watching (5e).
    private(set) var away = AwayState()
    // Whether secure keyboard entry is on (11b).
    private(set) var passwordPause = PasswordPause()
    // What macOS last said about asking each browser for its address (5g), by bundle id.
    private(set) var browserAccess: [String: BrowserAccess] = [:]

    var isAway: Bool { away.isAway }

    // Secure keyboard entry is on, while watching (11b). Not "away": nothing is recorded as time away.
    var isPasswordPaused: Bool { isWatching && passwordPause.isOn }

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            preferences.isAwarenessEnabled = isEnabled
            if isEnabled { isPaused = false }
            update(announce: true)
        }
    }

    var isTitlesEnabled: Bool {
        didSet {
            guard isTitlesEnabled != oldValue else { return }
            preferences.isWindowTitlesEnabled = isTitlesEnabled
            if isTitlesEnabled, !titles.isAllowed { _ = titles.requestAccess() }
            refreshTitlePermission()
            restartTitlePolling()
            if isTitlesEnabled { recordCurrent() }
        }
    }

    // Read Text on Screen (awareness level 3); off by default.
    var isScreenTextEnabled: Bool {
        didSet {
            guard isScreenTextEnabled != oldValue else { return }
            preferences.isScreenTextEnabled = isScreenTextEnabled
            diagnostics.add(isScreenTextEnabled ? "Screen text: on." : "Screen text: off.", at: Date())
            if isScreenTextEnabled {
                onNotice?(Self.screenTextNotice)
            } else {
                clearScreenRead()
            }
        }
    }

    // Use a Vision Model to See Pictures (Milestone 5d); off by default, needs screen text.
    var isVisionEnabled: Bool {
        didSet {
            guard isVisionEnabled != oldValue else { return }
            preferences.isVisionEnabled = isVisionEnabled
            diagnostics.add(isVisionEnabled ? "Vision model: on." : "Vision model: off.", at: Date())
        }
    }

    var exclusions: ExclusionList {
        didSet {
            preferences.exclusions = exclusions
            // Forget anything already seen from an app or window that's now excluded.
            for entry in log.entries where isNowExcluded(entry) {
                log.remove(entry.id)
            }
            // Addresses aren't kept, so a new domain is checked against the tab in front now.
            if exclusions.domains != oldValue.domains {
                restartTitlePolling()
                recordCurrent()
            }
            onWatchingChange?()
        }
    }

    var isWatching: Bool { isEnabled && !isPaused && isCompanionVisible }

    // True while watching and an excluded app or window is in front; Vexi shuts its eyes.
    var isOnExcluded: Bool { isWatching && log.entries.last?.isExcluded == true }

    // Set by the app delegate: the eye badge, the shut eyes and the menu follow
    // isWatching and isOnExcluded, and notices go to the thought bubble.
    @ObservationIgnored var onWatchingChange: (() -> Void)?
    @ObservationIgnored var onNotice: ((String) -> Void)?
    // Milestone 6: the diary, which gets each stretch once it has finished. Set by the app delegate.
    @ObservationIgnored var history: History?
    // Flashes the eye badge each time the screen is read.
    @ObservationIgnored var onScreenRead: (() -> Void)?

    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let source: any FrontAppSource
    @ObservationIgnored private let titles: any WindowTitleSource
    @ObservationIgnored private let screenReader: (any ScreenTextReader)?
    @ObservationIgnored private let focusedReader: (any FocusedContentReader)?
    @ObservationIgnored private let session: any SessionWatcher
    @ObservationIgnored private let browsers: any BrowserURLSource
    // The last website-check problem logged, so polling doesn't repeat it.
    @ObservationIgnored private var lastBrowserNote: String?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var trimTask: Task<Void, Never>?
    @ObservationIgnored private var titleTask: Task<Void, Never>?
    @ObservationIgnored private var isRecording = false
    @ObservationIgnored private var recordAgain = false
    // The last check couldn't read the window list, so the log may describe an earlier window.
    @ObservationIgnored private var lastRecordTimedOut = false
    @ObservationIgnored private var recordTask: Task<Void, Never>?
    @ObservationIgnored private var secureTask: Task<Void, Never>?
    @ObservationIgnored private let secure: any SecureInputSource
    @ObservationIgnored private var current: FrontApp?
    @ObservationIgnored private var lastExcludedNotice: Date?
    // Milestone 5f: Screen Recording changes while watching, and window-list timeouts seen.
    @ObservationIgnored private var permissionWatch = PermissionWatch()
    // The stretch now in front, saved to the diary when the next one starts (6).
    @ObservationIgnored private var openEntry: ActivityLog.Entry?
    @ObservationIgnored private var timeoutsSeen = FrontWindow.timeouts
    // The previous comment's read, as a hash only (5e, R3).
    @ObservationIgnored private var lastCommentFingerprint: ScreenText.Fingerprint?

    init(preferences: VexiPreferences, source: any FrontAppSource, titles: any WindowTitleSource,
         screenReader: (any ScreenTextReader)? = nil, session: any SessionWatcher,
         browsers: any BrowserURLSource, secure: any SecureInputSource = CarbonSecureInputSource(),
         focusedReader: (any FocusedContentReader)? = nil) {
        self.preferences = preferences
        self.secure = secure
        self.browsers = browsers
        self.source = source
        self.titles = titles
        self.screenReader = screenReader
        self.focusedReader = focusedReader
        self.session = session
        isEnabled = preferences.isAwarenessEnabled
        isTitlesEnabled = preferences.isWindowTitlesEnabled
        isScreenTextEnabled = preferences.isScreenTextEnabled
        isVisionEnabled = preferences.isVisionEnabled
        exclusions = preferences.exclusions
        refreshTitlePermission()
    }

    // UI tests replace NSWorkspace and the window list with scripted apps and titles.
    static func sources(arguments: [String] = ProcessInfo.processInfo.arguments)
        -> (apps: any FrontAppSource, titles: any WindowTitleSource) {
        guard arguments.contains(VexiPreferences.testPreferencesArgument) else {
            return (WorkspaceFrontAppSource(), ScreenCaptureTitleSource())
        }
        if arguments.contains(fakeHoppingArgument) {
            return (ScriptedFrontAppSource(script: ScriptedFrontAppSource.hoppingScript, repeats: true), ScriptedTitleSource())
        }
        if arguments.contains(fakePrivateArgument) {
            return (ScriptedFrontAppSource(script: ScriptedFrontAppSource.privateScript), ScriptedTitleSource())
        }
        if arguments.contains(fakeTitlesArgument) {
            // 5f: Screen Recording "turned off" a few seconds into watching.
            let titles = arguments.contains(ScriptedTitleSource.losePermissionArgument)
                ? ScriptedTitleSource(losePermissionAfter: ScriptedTitleSource.losePermissionDelay) : ScriptedTitleSource()
            return (ScriptedFrontAppSource(script: ScriptedFrontAppSource.titleScript), titles)
        }
        if arguments.contains(fakeActivityArgument) {
            return (ScriptedFrontAppSource(script: ScriptedFrontAppSource.appScript), ScriptedTitleSource())
        }
        return (WorkspaceFrontAppSource(), ScreenCaptureTitleSource())
    }

    // The real lock and sleep events, or a scripted lock for UI tests.
    static func sessionWatcher(arguments: [String] = ProcessInfo.processInfo.arguments) -> any SessionWatcher {
        arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(ScriptedSessionWatcher.launchArgument)
            ? ScriptedSessionWatcher() : WorkspaceSessionWatcher()
    }

    // The real secure-input check, or a scripted one for UI tests.
    static func secureInputSource(arguments: [String] = ProcessInfo.processInfo.arguments) -> any SecureInputSource {
        arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(ScriptedSecureInputSource.launchArgument)
            ? ScriptedSecureInputSource() : CarbonSecureInputSource()
    }

    // Apple Events to the real browsers, or a scripted Safari for UI tests.
    static func browserSource(arguments: [String] = ProcessInfo.processInfo.arguments) -> any BrowserURLSource {
        arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(ScriptedBrowserURLSource.launchArgument)
            ? ScriptedBrowserURLSource() : AppleEventsBrowserURLSource()
    }

    // The real reader, or canned text for UI tests.
    static func screenReader(arguments: [String] = ProcessInfo.processInfo.arguments) -> any ScreenTextReader {
        arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(FakeScreenTextReader.launchArgument)
            ? FakeScreenTextReader() : VisionScreenTextReader()
    }

    // Reads the front window's words once, for a comment or a chat question. Refuses
    // (without capturing anything) unless the switch, watching and titles are on, Screen
    // Recording is allowed and the window isn't excluded; the exclusions are checked
    // again after the read, in case the window changed. The text is never logged.
    func readScreen(for purpose: ScreenText.Purpose, cloudInUse: Bool = false) async -> Result<ScreenRead, ScreenText.Refusal> {
        checkSecureInput()
        recordCurrent()
        await recordTask?.value // one single-flight path, so the window-list gate never sees two reads
        if let refusal = ScreenText.refusal(isEnabled: isScreenTextEnabled, isWatching: isWatching,
                                            isTitlesEnabled: isTitlesEnabled, isAllowed: titles.isAllowed,
                                            isOnExcluded: isOnExcluded, cloudInUse: cloudInUse, isAway: isAway,
                                            isPasswordField: isPasswordPaused) {
            return refuse(refusal, purpose: purpose)
        }
        // A clip (20c F4) is written to disk, so it needs a fresh exclusion check, not the last one.
        if purpose == .clip, lastRecordTimedOut { return refuse(.failed, purpose: purpose) }
        guard let app = current, let screenReader else { return refuse(.noWindow, purpose: purpose) }
        let titleBefore = log.entries.last?.title
        let started = Date()
        let lines: [String]
        var picture: Data?
        var codes: [String] = []
        // A picture is taken only when the vision model is on (5d), and never for a QR code (11e).
        let wantsPicture = isVisionEnabled && purpose.takesPicture
        do {
            let capture = try await screenReader.read(frontWindowOf: app.pid, wantsPicture: wantsPicture,
                                                      wantsCodes: purpose == .qrCode)
            lines = capture.lines
            picture = capture.picture
            codes = capture.codes
        } catch ScreenTextError.noWindow {
            return refuse(.noWindow, purpose: purpose)
        } catch {
            return refuse(.failed, purpose: purpose)
        }
        // Things may have changed while reading: the app, the window or watching itself.
        checkSecureInput()
        recordCurrent()
        await recordTask?.value // one single-flight path, so the window-list gate never sees two reads
        guard isWatching, isScreenTextEnabled, current == app, !isOnExcluded, !isAway, !isPasswordPaused else {
            return refuse(isAway ? .away : isPasswordPaused ? .passwordField : isOnExcluded ? .excluded : .notWatching, purpose: purpose)
        }
        if purpose == .clip, lastRecordTimedOut { return refuse(.failed, purpose: purpose) }
        // A clip is named after the title: none is safer than the next tab's.
        let titleAfter = log.entries.last?.title
        let windowTitle = purpose == .clip && titleAfter != titleBefore ? nil : titleAfter
        let cleaned = ScreenText.clean(lines, limit: purpose.maxCharacters)
        guard !cleaned.text.isEmpty || !codes.isEmpty else { return refuse(.nothingRead, purpose: purpose) }
        let seconds = Date().timeIntervalSince(started)
        let read = ScreenRead(time: Date(), appName: app.name, purpose: purpose, text: cleaned.text,
                              droppedLines: cleaned.droppedLines, seconds: seconds,
                              windowTitle: windowTitle, picture: picture, hadPicture: picture != nil, codes: codes, truncated: cleaned.truncated)
        // Settings keeps only the text; the picture goes to the caller once and is then dropped.
        lastScreenRead = read.withoutPicture
        diagnostics.add("Screen read \(purpose.label): \(cleaned.text.count) characters, "
            + "\(cleaned.droppedLines) line\(cleaned.droppedLines == 1 ? "" : "s") dropped, "
            + (picture == nil ? "" : "picture for the vision model, ")
            + String(format: "%.1f s.", seconds), at: Date())
        onScreenRead?()
        return .success(read)
    }

    // The real reader, or canned text for UI tests.
    static func focusedReader(arguments: [String] = ProcessInfo.processInfo.arguments) -> any FocusedContentReader {
        arguments.contains(VexiPreferences.testPreferencesArgument) && arguments.contains(FakeFocusedContentReader.launchArgument)
            ? FakeFocusedContentReader() : AccessibilityFocusedContentReader()
    }

    // Reads the text selected in the front app, else the file open in its front window, once, when the user asks
    // to summarise it (Summarise scope). Refuses before reading anything unless Vexi is watching and the window is
    // not excluded, and checks again after the read. Nothing is logged but counts.
    func readFocused(cloudInUse: Bool) async -> Result<FocusedContent.Read, FocusedContent.Refusal> {
        checkSecureInput()
        recordCurrent()
        await recordTask?.value
        func refuse(_ refusal: FocusedContent.Refusal) -> Result<FocusedContent.Read, FocusedContent.Refusal> {
            diagnostics.add("Summary read: not read, \(refusal.reason).", at: Date())
            return .failure(refusal)
        }
        if let refusal = FocusedContent.refusal(isWatching: isWatching, isAway: isAway, isPasswordField: isPasswordPaused,
                                                isOnExcluded: isOnExcluded, isAllowed: true, cloudInUse: cloudInUse) {
            return refuse(refusal)
        }
        // macOS asks once here; nothing was read before the permission is clear.
        guard let focusedReader, let app = current else { return refuse(.noWindow) }
        guard focusedReader.ensureAllowed() else { return refuse(.notAllowed) }
        let snapshot = await focusedReader.read(pid: app.pid)
        checkSecureInput()
        recordCurrent()
        await recordTask?.value
        guard isWatching, current == app, !isOnExcluded, !isAway, !isPasswordPaused, !snapshot.isSecureField else {
            return refuse(isAway ? .away : (isPasswordPaused || snapshot.isSecureField) ? .passwordField : isOnExcluded ? .excluded : .notWatching)
        }
        if snapshot.finderDenied { return refuse(.finderNotAllowed) }
        let lines: [String]
        let source: FocusedContent.Read.Source
        if let selected = snapshot.selectedText, !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines = selected.components(separatedBy: .newlines)
            source = .selection
        } else if let url = snapshot.documentURL {
            switch await FocusedContent.fileLines(at: url) {
            case .failure(let refusal): return refuse(refusal)
            case .success(let found):
                lines = found
                source = .file(name: url.lastPathComponent)
            }
        } else {
            return refuse(.nothingFocused)
        }
        let cleaned = ScreenText.clean(lines, limit: FocusedContent.maxCharacters)
        guard !cleaned.text.isEmpty else { return refuse(.nothingRead) }
        diagnostics.add("Summary read: \(cleaned.text.count) characters, \(cleaned.droppedLines) line"
            + "\(cleaned.droppedLines == 1 ? "" : "s") dropped.", at: Date())
        return .success(FocusedContent.Read(source: source, appName: app.name, text: cleaned.text,
                                            droppedLines: cleaned.droppedLines))
    }

    // Reads secure keyboard entry now (also polled every 2 seconds while watching), so a
    // read or comment decision never relies on an old answer.
    func checkSecureInput() {
        guard isWatching else { return }
        guard passwordPause.update(secure.isOn) else { return }
        diagnostics.add(passwordPause.isOn ? PasswordPause.startedLine : PasswordPause.endedLine, at: Date())
        if !passwordPause.isOn { recordCurrent() }
        onWatchingChange?()
    }

    private func refuse(_ refusal: ScreenText.Refusal, purpose: ScreenText.Purpose) -> Result<ScreenRead, ScreenText.Refusal> {
        diagnostics.add("Screen read \(purpose.label): not read, \(refusal.reason).", at: Date())
        return .failure(refusal)
    }

    func clearScreenRead() {
        lastScreenRead = nil
        lastCommentFingerprint = nil
    }

    // Before a comment with a picture (5e, R3): whether the front window is the same as at
    // the previous comment's read, so the picture needn't go to the vision model again.
    // Remembers this read for next time.
    func isUnchangedSinceLastComment(_ read: ScreenRead) -> Bool {
        let unchanged = ScreenText.isUnchanged(read, since: lastCommentFingerprint)
        lastCommentFingerprint = ScreenText.fingerprint(of: read)
        if unchanged {
            lastScreenRead?.hadPicture = false
            diagnostics.add("Comment: front window unchanged since the last comment, picture not sent.", at: Date())
        }
        return unchanged
    }

    private func isNowExcluded(_ entry: ActivityLog.Entry) -> Bool {
        if let id = entry.bundleID, exclusions.isExcluded(id) { return true }
        if let title = entry.title, exclusions.isExcluded(title: title) { return true }
        return false
    }

    // Opens the Screen & System Audio Recording pane of System Settings.
    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // Checks again, for example when Settings opens after the user allowed it.
    func refreshTitlePermission() {
        let allowed = titles.isAllowed
        // While watching with titles on, Screen Recording being turned off (or back on)
        // is said once in the bubble and logged (5f).
        if isWatching, isTitlesEnabled, let change = permissionWatch.update(allowed: allowed) {
            switch change {
            case .lost:
                diagnostics.add("Screen Recording: turned off while watching; app names only.", at: Date())
                onNotice?(preferences.isPersonalityEnabled ? Self.permissionLostNotice : Self.permissionLostNoticePlain)
            case .restored:
                diagnostics.add("Screen Recording: turned back on; titles again.", at: Date())
            }
        }
        let needed = isTitlesEnabled && !allowed
        if needed != needsTitlePermission || diagnostics.lines.isEmpty {
            diagnostics.add(isTitlesEnabled
                ? (needed ? "Screen Recording: not allowed, so no titles." : "Screen Recording: allowed.")
                : "Window titles: off.", at: Date())
        }
        needsTitlePermission = needed
    }

    // The supported browsers on this Mac, for Settings.
    var installedBrowsers: [SupportedBrowser] {
        SupportedBrowser.all.filter { browsers.isInstalled($0) }
    }

    // Checks again without prompting, for example when Settings opens.
    func refreshBrowserAccess() {
        for browser in installedBrowsers {
            browserAccess[browser.bundleID] = browsers.access(to: browser)
        }
    }

    // From Settings: shows macOS's prompt for this browser if it hasn't been answered.
    func requestBrowserAccess(_ browser: SupportedBrowser) async {
        let access = await browsers.requestAccess(to: browser)
        browserAccess[browser.bundleID] = access
        diagnostics.add("Websites: \(browser.name) \(Self.describe(access)).", at: Date())
        lastBrowserNote = nil
        recordCurrent()
    }

    static func describe(_ access: BrowserAccess) -> String {
        switch access {
        case .allowed: "allowed"
        case .refused: "refused, so title rules only"
        case .notAsked: "not asked yet, so title rules only"
        case .notRunning: "not running"
        case .unknown: "didn't say"
        }
    }

    // The front tab's host when a supported browser is in front, it's allowed and there's
    // a domain to check it against; otherwise nil, and only title rules apply. The address
    // is never kept or logged.
    private func frontTabHost(of app: FrontApp) -> String? {
        guard !exclusions.domains.isEmpty, let browser = SupportedBrowser.named(app.bundleID) else { return nil }
        if browserAccess[browser.bundleID] != .allowed, browserAccess[browser.bundleID] != .refused {
            browserAccess[browser.bundleID] = browsers.access(to: browser)
        }
        let access = browserAccess[browser.bundleID] ?? .unknown
        guard access == .allowed else {
            noteBrowser("Websites: \(browser.name) \(Self.describe(access)).")
            return nil
        }
        var refused = false
        let url = browsers.frontTabURL(of: browser, refused: &refused)
        if refused {
            browserAccess[browser.bundleID] = .refused
            noteBrowser("Websites: \(browser.name) \(Self.describe(.refused)).")
            return nil
        }
        guard let url else {
            noteBrowser("Websites: no address from \(browser.name) this time; title rules only.")
            return nil
        }
        lastBrowserNote = nil
        return URL(string: url)?.host()
    }

    private func noteBrowser(_ text: String) {
        guard text != lastBrowserNote else { return }
        lastBrowserNote = text
        diagnostics.add(text, at: Date())
    }

    func clearDiagnostics() {
        diagnostics.clear()
    }

    // A line in the diagnostics log from elsewhere, such as the comment engine.
    func note(_ text: String) {
        diagnostics.add(text, at: Date())
    }

    // When the current watching run started, or nil while not watching.
    private(set) var watchingSince: Date?

    // Whether the front app's frontmost window covers a whole display. Window bounds need
    // no permission; no title or content is read.
    func isFrontFullScreen() -> Bool {
        guard let pid = current?.pid else { return false }
        guard let window = FrontWindow.pick(from: FrontWindow.onScreen(), pid: pid),
              let bounds = FrontWindow.bounds(of: window) else { return false }
        return NSScreen.screens.contains { $0.frame.size == bounds.size }
    }

    func pause() {
        guard isEnabled, !isPaused else { return }
        isPaused = true
        update(announce: true)
    }

    func resume() {
        guard isEnabled, isPaused else { return }
        isPaused = false
        update(announce: true)
    }

    // Hiding Vexi stops watching; showing it again resumes if Watch My Work is on.
    func setCompanionVisible(_ visible: Bool) {
        guard visible != isCompanionVisible else { return }
        isCompanionVisible = visible
        update(announce: false)
    }

    func remove(_ entry: ActivityLog.Entry) {
        // Removed before it finished, so it never reaches the diary.
        if entry.id == openEntry?.id { openEntry = nil }
        log.remove(entry.id)
        onWatchingChange?()
    }

    func clear() {
        openEntry = nil
        log.clear()
        onWatchingChange?()
    }

    // How long an entry was in front, for review in Settings.
    func duration(of entry: ActivityLog.Entry) -> TimeInterval {
        log.duration(of: entry, now: Date())
    }

    private func update(announce: Bool) {
        if isWatching, !isRunning {
            isRunning = true
            source.start { [weak self] app in self?.record(app) }
            startTrimming()
            restartTitlePolling()
            session.start { [weak self] event in self?.apply(event) }
            secure.watchingChanged(true)
            secureTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.checkSecureInput()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            if announce { onNotice?(Self.watchingNotice) }
            watchingSince = Date()
            diagnostics.add("Watching: started.", at: Date())
        } else if !isWatching, isRunning {
            isRunning = false
            source.stop()
            trimTask?.cancel()
            trimTask = nil
            restartTitlePolling()
            session.stop()
            secureTask?.cancel()
            secureTask = nil
            secure.watchingChanged(false)
            passwordPause = PasswordPause()
            permissionWatch.reset()
            away = AwayState()
            current = nil
            watchingSince = nil
            lastExcludedNotice = nil
            closeOpenEntry(at: Date())
            log.clear()
            lastScreenRead = nil
            lastCommentFingerprint = nil
            diagnostics.add("Watching: stopped (" + (!isEnabled ? "switched off" : isPaused ? "paused" : "Nissling hidden")
                + "); what Nissling saw is forgotten.", at: Date())
            if announce { onNotice?(Self.pausedNotice) }
        }
        onWatchingChange?()
    }

    private func record(_ app: FrontApp) {
        guard isWatching, app.bundleID != Bundle.main.bundleIdentifier,
              !AwayState.isSystemScreen(app.bundleID) else { return }
        current = app
        recordCurrent()
    }

    // A lock, sleep or session event. Going away adds one "Away" entry; coming back
    // records the app in front again, which counts as a switch for the comment rules.
    private func apply(_ event: AwayState.Event) {
        guard isWatching else { return }
        let reason = away.reason
        guard away.apply(event) else { return }
        let now = Date()
        if away.isAway {
            log.recordAway(at: now)
            syncHistory()
            diagnostics.add("Away: \(away.reason ?? "away").", at: now)
        } else {
            diagnostics.add("Back (was: \(reason ?? "away")).", at: now)
            recordCurrent()
        }
        onWatchingChange?()
    }

    // Records the current front app, with its window title when titles are on and
    // allowed. A title containing a private-browsing marker or one of the user's title
    // words makes the whole entry excluded.
    // When a new stretch starts, the one before it has finished: it goes to the diary
    // (Milestone 6), unless it was removed or excluded in the meantime.
    private func syncHistory() {
        guard let last = log.entries.last, last.id != openEntry?.id else { return }
        if let open = openEntry, log.entries.contains(where: { $0.id == open.id }) {
            history?.record(open, end: last.start)
        }
        openEntry = last
    }

    // Watching stopped: the stretch in front ends now.
    private func closeOpenEntry(at date: Date) {
        if let open = openEntry, log.entries.contains(where: { $0.id == open.id }) {
            history?.record(open, end: date)
        }
        openEntry = nil
    }

    // Logs any window-list calls that timed out since the last check (5f).
    private func noteTimeouts() {
        let now = FrontWindow.timeouts
        guard now != timeoutsSeen else { return }
        diagnostics.add("Window list: timed out (\(now - timeoutsSeen) call\(now - timeoutsSeen == 1 ? "" : "s")); skipped this check.", at: Date())
        timeoutsSeen = now
    }

    // Fire and forget: one record runs at a time, and calls made meanwhile are merged into
    // one more run, so the 5-second poll can't pile up behind a slow window list.
    private func recordCurrent() {
        recordAgain = true
        guard !isRecording else { return }
        isRecording = true
        recordTask = Task { [weak self] in
            while let self, self.recordAgain {
                self.recordAgain = false
                await self.recordCurrentNow()
            }
            self?.isRecording = false
        }
    }

    // The window list is awaited, not blocked on, so the main thread stays free (5f).
    private func recordCurrentNow() async {
        guard isWatching, !isAway, !isPasswordPaused, let app = current else { return }
        refreshTitlePermission()
        let allowed = titles.isAllowed
        let timeoutsBefore = FrontWindow.timeouts
        let title = isTitlesEnabled && allowed ? await titles.titleAsync(ofFrontWindowOf: app.pid) : nil
        // State may have changed while waiting.
        guard isWatching, !isAway, !isPasswordPaused, current == app else { return }
        let listTimedOut = FrontWindow.timeouts != timeoutsBefore
        noteTimeouts()
        lastRecordTimedOut = listTimedOut
        // No title means exclusions can't match: keep the last entry and its state rather than fail open.
        if listTimedOut { return }
        let reason = exclusions.reason(bundleID: app.bundleID, title: title,
                                       host: frontTabHost(of: app))
        let excluded = reason != nil
        let now = Date()
        let titleState: AwarenessDiagnostics.TitleState = !isTitlesEnabled ? .off
            : !allowed ? .notAllowed
            : title.map { .read(characters: $0.count) } ?? .unavailable
        diagnostics.front(app: app.name, bundleID: app.bundleID, title: titleState, reason: reason, at: now)
        let wasOnExcluded = isOnExcluded
        if log.record(appName: app.name, bundleID: app.bundleID, title: title, isExcluded: excluded, at: now) {
            announceExcluded(at: now)
        }
        syncHistory()
        if isOnExcluded != wasOnExcluded { onWatchingChange?() }
    }

    // One bubble per move onto something excluded, at most once every 10 seconds so
    // switching back and forth doesn't spam it.
    private func announceExcluded(at now: Date) {
        if let last = lastExcludedNotice, now.timeIntervalSince(last) < Self.excludedNoticeGap {
            diagnostics.add("Bubble: skipped, one was shown under 10 seconds ago.", at: now)
            return
        }
        lastExcludedNotice = now
        diagnostics.add("Bubble: excluded-window notice shown; eyes shut.", at: now)
        onNotice?(preferences.isPersonalityEnabled ? Self.excludedNotice : Self.excludedNoticePlain)
    }

    // Re-reads the front window's title every few seconds while watching with titles on,
    // or with website domains listed, so a tab change is noticed.
    private func restartTitlePolling() {
        titleTask?.cancel()
        titleTask = nil
        guard isRunning, isTitlesEnabled || !exclusions.domains.isEmpty else { return }
        titleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.titleInterval)
                guard !Task.isCancelled else { return }
                self?.recordCurrent()
            }
        }
    }

    // Keeps the list to the last 30 minutes while watching, once a minute.
    private func startTrimming() {
        trimTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.log.trim(now: Date())
                if self?.lastScreenRead?.isExpired(now: Date()) == true { self?.lastScreenRead = nil }
            }
        }
    }
}

struct FrontApp: Equatable, Sendable {
    let name: String
    let bundleID: String
    let pid: pid_t
}

// Reports the app in front now, then every change, until stopped.
@MainActor
protocol FrontAppSource: AnyObject {
    func start(_ onChange: @escaping @MainActor (FrontApp) -> Void)
    func stop()
}

// The title of an app's frontmost window, which needs Screen Recording permission.
@MainActor
protocol WindowTitleSource: AnyObject {
    var isAllowed: Bool { get }
    // Shows macOS's permission prompt the first time; true if already allowed.
    func requestAccess() -> Bool
    func title(ofFrontWindowOf pid: pid_t) -> String?
    // Same answer without blocking the main thread on a slow window server.
    func titleAsync(ofFrontWindowOf pid: pid_t) async -> String?
}

extension WindowTitleSource {
    func titleAsync(ofFrontWindowOf pid: pid_t) async -> String? { title(ofFrontWindowOf: pid) }
}

// Reads titles from the window list. Only the title is used; window contents are never
// captured.
@MainActor
final class ScreenCaptureTitleSource: WindowTitleSource {
    var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    func requestAccess() -> Bool { CGRequestScreenCaptureAccess() }

    func title(ofFrontWindowOf pid: pid_t) -> String? {
        // The front window by the shared rule, skipping tiny helper windows (22 October 2026).
        let window = FrontWindow.pick(from: FrontWindow.onScreen(), pid: pid)
        return (window?[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    func titleAsync(ofFrontWindowOf pid: pid_t) async -> String? {
        let windows = await FrontWindow.onScreenAsync(timeout: FrontWindow.timeout) ?? []
        let window = FrontWindow.pick(from: windows, pid: pid)
        return (window?[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

// For UI tests: titles keyed by the scripted apps' made-up process ids, always allowed.
@MainActor
final class ScriptedTitleSource: WindowTitleSource {
    static let titles: [pid_t: String] = [
        101: "Notes.txt",
        103: "Big Bank – Sign in",
        104: "Vexi.xcodeproj",
        105: "Actualités — Mozilla Firefox — Navigation privée de Mozilla Firefox",
    ]
    static let losePermissionArgument = "--vexi-fake-lose-permission"
    static let losePermissionDelay: TimeInterval = 8

    // With a delay (5f tests), Screen Recording reads as "turned off" that long after the
    // first title read. The clock starts there, not at the first permission check, because
    // Vexi checks the permission at launch, long before watching starts.
    private let losePermissionAfter: TimeInterval?
    private var firstTitleRead: Date?

    init(losePermissionAfter: TimeInterval? = nil) {
        self.losePermissionAfter = losePermissionAfter
    }

    var isAllowed: Bool {
        guard let losePermissionAfter, let firstTitleRead else { return true }
        return Date().timeIntervalSince(firstTitleRead) < losePermissionAfter
    }
    func requestAccess() -> Bool { true }
    func title(ofFrontWindowOf pid: pid_t) -> String? {
        if firstTitleRead == nil { firstTitleRead = Date() }
        return Self.titles[pid]
    }
}

@MainActor
final class WorkspaceFrontAppSource: FrontAppSource {
    private var observer: Any?

    func start(_ onChange: @escaping @MainActor (FrontApp) -> Void) {
        guard observer == nil else { return }
        if let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier {
            onChange(FrontApp(name: app.localizedName ?? id, bundleID: id, pid: app.processIdentifier))
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let app, let id = app.bundleIdentifier else { return }
            let front = FrontApp(name: app.localizedName ?? id, bundleID: id, pid: app.processIdentifier)
            MainActor.assumeIsolated { onChange(front) }
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }
}

// For UI tests: a scripted sequence of apps, a moment apart. The 5a script is TextEdit,
// an excluded password manager, then Xcode; the 5b script adds Safari on a bank page; the
// 5e script has a French private Firefox window instead.
@MainActor
final class ScriptedFrontAppSource: FrontAppSource {
    static let appScript = [
        FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 101),
        FrontApp(name: "1Password", bundleID: "com.1password.1password", pid: 102),
        FrontApp(name: "Xcode", bundleID: "com.apple.dt.Xcode", pid: 104),
    ]
    static let titleScript = [
        FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 101),
        FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 103),
        FrontApp(name: "Xcode", bundleID: "com.apple.dt.Xcode", pid: 104),
    ]
    static let privateScript = [
        FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 101),
        FrontApp(name: "Firefox", bundleID: "org.mozilla.firefox", pid: 105),
        FrontApp(name: "Xcode", bundleID: "com.apple.dt.Xcode", pid: 104),
    ]
    static let hoppingScript = [
        FrontApp(name: "TextEdit", bundleID: "com.apple.TextEdit", pid: 101),
        FrontApp(name: "Safari", bundleID: "com.apple.Safari", pid: 103),
        FrontApp(name: "Xcode", bundleID: "com.apple.dt.Xcode", pid: 104),
        FrontApp(name: "Notes", bundleID: "com.apple.Notes", pid: 106),
        FrontApp(name: "Mail", bundleID: "com.apple.mail", pid: 107),
        FrontApp(name: "Finder", bundleID: "com.apple.finder", pid: 108),
        FrontApp(name: "Preview", bundleID: "com.apple.Preview", pid: 109),
        FrontApp(name: "Calendar", bundleID: "com.apple.iCal", pid: 110),
        FrontApp(name: "Music", bundleID: "com.apple.Music", pid: 111),
    ]
    private let script: [FrontApp]
    private let repeats: Bool
    private var task: Task<Void, Never>?

    init(script: [FrontApp], repeats: Bool = false) {
        self.script = script
        self.repeats = repeats
    }

    func start(_ onChange: @escaping @MainActor (FrontApp) -> Void) {
        task?.cancel()
        let script = script
        let repeats = repeats
        task = Task {
            repeat {
                for app in script {
                    try? await Task.sleep(for: .milliseconds(700))
                    guard !Task.isCancelled else { return }
                    onChange(app)
                }
            } while repeats && !Task.isCancelled
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
