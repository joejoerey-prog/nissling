import Foundation

// Apps and windows Vexi never watches. A built-in list covers password managers and
// System Settings; the user can add apps, and remove built-in entries after a
// confirmation in Settings. With window titles on, a window whose title contains a
// private-browsing marker or one of the user's title words (such as their bank's name)
// counts as excluded too. With website domains listed (Milestone 5g), a supported browser
// whose front tab is on one of them, or below it, is excluded whatever its title says.
struct ExclusionList: Equatable, Sendable {
    struct App: Identifiable, Equatable, Sendable {
        let bundleID: String
        let name: String
        let isBuiltIn: Bool

        var id: String { bundleID }
    }

    static let builtIn: [(bundleID: String, name: String)] = [
        ("com.1password.1password", "1Password"),
        ("com.agilebits.onepassword7", "1Password 7"),
        ("com.bitwarden.desktop", "Bitwarden"),
        ("com.apple.keychainaccess", "Keychain Access"),
        ("com.apple.Passwords", "Passwords"),
        ("com.apple.systempreferences", "System Settings"),
    ]

    // Private-mode words browsers put in window titles, in English, French, German,
    // Spanish and Italian (Milestone 5e). Taken from the browsers' own translations on
    // 22/10/2026: Firefox's browser.ftl "browser-main-private-window-title", and
    // Chromium's "IDS_ACCESSIBLE_INCOGNITO_WINDOW_TITLE_FORMAT" (used by Chrome and
    // Chromium-based browsers unless they change it). Edge's "InPrivate" is its own term.
    // Matched ignoring case; a normal window that happens to match is skipped, which is
    // the safer mistake.
    static let privateWindowMarkers = [
        "Private Browsing",     // Firefox, en
        "Navigation privée",    // Firefox and Chromium, fr
        "Privater Modus",       // Firefox, de
        "Navegación privada",   // Firefox, es
        "Navigazione anonima",  // Firefox, it
        "Incognito",            // Chromium, en and it ("In incognito")
        "Incógnito",            // Chromium, es
        "(anonym)",             // Chromium, de; with brackets, as "anonym" alone is common
        "InPrivate",            // Edge
    ]

    var added: [String] = []
    var removedBuiltIns: [String] = []
    var titleWords: [String] = []
    var domains: [String] = []

    func isExcluded(_ bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        return activeBuiltIns.contains { $0.lowercased() == key } || added.contains { $0.lowercased() == key }
    }

    // Why something is excluded, for the diagnostics log.
    enum Reason: Equatable, Sendable {
        case app
        case titleWord(String)
        case privateWindow(String)
        // Which domain matched isn't kept, so the log can't hint at the address.
        case domain
    }

    func isExcluded(title: String) -> Bool {
        reason(bundleID: nil, title: title) != nil
    }

    // The first rule that excludes this app or window, or nil if none does.
    // The host is the front tab's, when a supported browser is in front and answered.
    func reason(bundleID: String?, title: String?, host: String? = nil) -> Reason? {
        if let bundleID, isExcluded(bundleID) { return .app }
        if let host, domains.contains(where: { Self.host(host, isOn: $0) }) { return .domain }
        guard let title else { return nil }
        if let marker = Self.privateWindowMarkers.first(where: { title.localizedCaseInsensitiveContains($0) }) {
            return .privateWindow(marker)
        }
        if let word = titleWords.first(where: { title.localizedCaseInsensitiveContains($0) }) {
            return .titleWord(word)
        }
        return nil
    }

    // Words of at least two characters, without repeats (ignoring case).
    mutating func addTitleWord(_ word: String) {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2,
              !titleWords.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        titleWords.append(trimmed)
    }

    mutating func removeTitleWord(_ word: String) {
        titleWords.removeAll { $0 == word }
    }

    // A domain as the user typed it, or a pasted address, reduced to a bare lower-case
    // host without "www.", a port or a path. Nil unless it looks like a domain: at least
    // two parts, with letters, digits and hyphens only.
    static func normalisedDomain(_ text: String) -> String? {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = host.range(of: "://") { host = String(host[range.upperBound...]) }
        if let end = host.firstIndex(where: { "/?#".contains($0) }) { host = String(host[..<end]) }
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ label in
            !label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }) else { return nil }
        return host
    }

    // A host is on a domain when it is the domain or one of its subdomains:
    // natwest.com covers www.natwest.com but not notnatwest.com.
    static func host(_ host: String, isOn domain: String) -> Bool {
        var host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        return host == domain || host.hasSuffix("." + domain)
    }

    mutating func addDomain(_ text: String) {
        guard let domain = Self.normalisedDomain(text), !domains.contains(domain) else { return }
        domains.append(domain)
    }

    mutating func removeDomain(_ domain: String) {
        domains.removeAll { $0 == domain }
    }

    // Built-in entries first, in their fixed order, then the user's own.
    func apps(named name: (String) -> String?) -> [App] {
        let builtIns = Self.builtIn
            .filter { !removedBuiltIns.contains($0.bundleID) }
            .map { App(bundleID: $0.bundleID, name: $0.name, isBuiltIn: true) }
        let own = added.map { App(bundleID: $0, name: name($0) ?? $0, isBuiltIn: false) }
        return builtIns + own
    }

    mutating func add(_ bundleID: String) {
        guard !bundleID.isEmpty else { return }
        if Self.builtIn.contains(where: { $0.bundleID == bundleID }) {
            removedBuiltIns.removeAll { $0 == bundleID }
        } else if !added.contains(bundleID) {
            added.append(bundleID)
        }
    }

    mutating func remove(_ bundleID: String) {
        if Self.builtIn.contains(where: { $0.bundleID == bundleID }) {
            if !removedBuiltIns.contains(bundleID) { removedBuiltIns.append(bundleID) }
        } else {
            added.removeAll { $0 == bundleID }
        }
    }

    private var activeBuiltIns: [String] {
        Self.builtIn.map(\.bundleID).filter { !removedBuiltIns.contains($0) }
    }
}
