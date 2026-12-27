import AppKit
import Observation

// Vexi's persistent memory: the folder the user chose, the notes in it, and the search
// index built from them. Memory is off until a folder is chosen; nothing leaves the Mac.
@MainActor
@Observable
final class MemoryStore {
    // UI tests pass this, with --vexi-test-preferences, to use a folder inside Vexi's
    // own container instead of the user's chosen folder.
    static let testFolderArgument = "--vexi-test-memory-folder"
    static let missingFolderMessage = "Nissling can't find your memory folder. Choose it again below."
    static let readFailedMessage = "Nissling couldn't read your memory notes just now. It will try again."

    private(set) var notes: [MemoryNote] = []  // newest first
    private(set) var folder: URL?
    private(set) var problem: String?
    // How many times the tidy or a rival check asked for a whole-folder re-read (`refresh`, `rivals(for:)`).
    // For tests: the tidy must ask once a run, not once a note.
    @ObservationIgnored private(set) var folderRereads = 0

    var isLearningEnabled: Bool {
        didSet { preferences.isLearningEnabled = isLearningEnabled }
    }

    var isActive: Bool { folder != nil }
    // What the switch shows: learning runs only with a folder. The stored choice waits for one.
    var isLearningActive: Bool { isActive && isLearningEnabled }
    var isSyncedFolder: Bool { folder.map(MemoryVault.isSyncedLocation) ?? false }

    @ObservationIgnored private let preferences: VexiPreferences
    @ObservationIgnored private let isTesting: Bool
    @ObservationIgnored private var vault: MemoryVault?
    @ObservationIgnored private var index: MemoryIndex?
    @ObservationIgnored private var accessedURL: URL?
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?

    init(preferences: VexiPreferences, arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.preferences = preferences
        isLearningEnabled = preferences.isLearningEnabled
        isTesting = arguments.contains(Self.testFolderArgument)
            && arguments.contains(VexiPreferences.testPreferencesArgument)

        if isTesting, let support = Self.applicationSupport {
            let testFolder = support.appending(path: "VexiTestMemory", directoryHint: .isDirectory)
            if arguments.contains(VexiPreferences.resetPreferencesArgument) {
                try? FileManager.default.removeItem(at: testFolder)
            }
            try? FileManager.default.createDirectory(at: testFolder, withIntermediateDirectories: true)
            activate(testFolder, securityScoped: false)
        } else if let bookmark = preferences.memoryFolderBookmark {
            restore(from: bookmark)
        }
    }

    // MARK: - Choosing the folder

    // Called with the folder picked in Settings. The bookmark keeps Vexi's sandbox
    // permission to it across launches.
    func chooseFolder(_ url: URL) {
        do {
            let bookmark = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            preferences.memoryFolderBookmark = bookmark
            restore(from: bookmark)
        } catch {
            problem = "Nissling couldn't keep permission to use that folder. Try choosing it again."
        }
    }

    private func restore(from bookmark: Data) {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            deactivate(problem: Self.missingFolderMessage)
            return
        }
        if isStale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            preferences.memoryFolderBookmark = fresh
        }
        activate(url, securityScoped: true)
    }

    private func activate(_ url: URL, securityScoped: Bool) {
        deactivate(problem: nil)
        if securityScoped {
            guard url.startAccessingSecurityScopedResource() else {
                problem = Self.missingFolderMessage
                return
            }
            accessedURL = url
        }
        let vault = MemoryVault(root: url)
        guard vault.isReachable else {
            deactivate(problem: Self.missingFolderMessage)
            return
        }
        do {
            try vault.prepare()
        } catch {
            deactivate(problem: "Nissling can't write to that folder. Choose another one.")
            return
        }
        self.vault = vault
        folder = url
        problem = nil
        index = openIndex()
        reload(force: true)
        startWatching(vault.memoriesFolder)
    }

    private func deactivate(problem: String?) {
        watcher?.cancel()
        watcher = nil
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
        vault = nil
        index = nil
        folder = nil
        notes = []
        self.problem = problem
    }

    // MARK: - Index and change watching

    private static var applicationSupport: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    // The index lives in Vexi's own container, never in the user's folder. If the file
    // can't be opened, an in-memory index is used instead; it's rebuilt from the notes anyway.
    private func openIndex() -> MemoryIndex? {
        if let support = Self.applicationSupport.map({ AppFolder.url(in: $0) }) {
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let file = support.appending(path: isTesting ? "memory-index-test.sqlite" : "memory-index.sqlite")
            if let index = try? MemoryIndex(fileURL: file) { return index }
        }
        return try? MemoryIndex(fileURL: nil)
    }

    // Re-reads notes that changed on disk and rebuilds the index if anything did.
    private func reload(force: Bool = false) {
        guard let vault else { return }
        guard vault.isReachable else {
            deactivate(problem: Self.missingFolderMessage)
            return
        }
        do {
            if !FileManager.default.fileExists(atPath: vault.memoriesFolder.path) {
                try vault.prepare()
            }
            let (loaded, changed) = try vault.load()
            if problem == Self.readFailedMessage { problem = nil }
            guard changed || force else { return }
            notes = loaded.sorted { $0.updated > $1.updated }
            try? index?.rebuild(with: notes)
        } catch {
            // The folder is still there (a sync hiccup, say): keep the last good notes and retry next time.
            problem = Self.readFailedMessage
        }
    }

    // Watches the Memories folder so edits and deletions made in Obsidian or Finder are
    // picked up while Vexi runs. Notes are also re-read before every recall.
    private func startWatching(_ folder: URL) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
    }

    // MARK: - Using memory

    // The memories to give the model for this message: search hits, then recent ones.
    func relevant(to message: String) -> [MemoryNote] {
        reload()
        guard let index else { return [] }
        let byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let terms = MemoryRecall.searchTerms(in: message)
        let hits = index.search(terms: terms, limit: MemoryRecall.maxMemories)
            .compactMap { byID[$0] }
        return MemoryRecall.select(searchHits: hits, recent: notes, hasSearchTerms: !terms.isEmpty)
    }

    // Current notes that might say the same thing as this fact. The user's exact words are
    // searched too, so "Eats fish" still finds "Is vegetarian".
    func rivals(for candidate: MemoryExtractor.Candidate) -> [MemoryNote] {
        reload()
        folderRereads += 1
        return searchSimilar(to: candidate.text + " " + candidate.evidence)
    }

    // Re-reads the folder once, so the notes and the index are current. The daily tidy calls it once
    // at the start of a run and then uses `neighbours(of:)` for every note (Milestone 20b stage 2).
    func refresh() {
        reload()
        folderRereads += 1
    }

    // The notes most like this one, from the notes and index as they are now. The same search as
    // `rivals(for:)` with this note's text, but it does not re-read the folder.
    func neighbours(of note: MemoryNote) -> [MemoryNote] {
        searchSimilar(to: note.text + " ")
    }

    // One note as it is on disk now, read from its own file only (not the folder). Nil if the note
    // is gone or moved. The tidy uses it to see whether a note changed while the model was judging it.
    func freshNote(_ id: UUID) -> MemoryNote? {
        guard let url = vault?.files[id], let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return MemoryNote.parse(text)
    }

    private func searchSimilar(to text: String) -> [MemoryNote] {
        guard let index else { return [] }
        let byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return index.search(terms: MemoryRecall.searchTerms(in: text), limit: 5).compactMap { byID[$0] }
    }

    // Saves a new memory. One that replaces another is still a new note; the old note moves
    // to Memories/Old. Returns nil if memory is off.
    @discardableResult
    func save(_ candidate: MemoryExtractor.Candidate, source: String? = nil) -> MemoryNote? {
        guard let vault else { return nil }
        reload()
        let note = MemoryNote(text: candidate.text, category: candidate.category,
                              source: source ?? MemoryNote.source(for: .now), evidence: candidate.evidence)
        do {
            // The new note goes first, so a failure can't lose a fact.
            try vault.write(note)
            if let id = candidate.updating, notes.contains(where: { $0.id == id }) {
                try vault.supersede(id, by: note.id)
            }
        } catch {
            problem = "Nissling couldn't save a memory to your folder."
            reload(force: true)
            return nil
        }
        reload(force: true)
        return note
    }

    // Merges two notes that already exist (Milestone 20b stage 2): the old one moves to
    // Memories/Old, marked as replaced by the other, which is left as it is. Unlike `save`, it
    // writes no new note. `restore` undoes it. False when either note is missing or the move fails.
    @discardableResult
    func merge(_ id: UUID, into newID: UUID) -> Bool {
        guard let vault else { return false }
        reload()
        guard id != newID, notes.contains(where: { $0.id == id }), notes.contains(where: { $0.id == newID }) else { return false }
        do {
            try vault.supersede(id, by: newID)
        } catch {
            problem = "Nissling couldn't move a memory in your folder."
            reload(force: true)
            return false
        }
        reload(force: true)
        return true
    }

    // The file name of a current memory note, for the tidy log and `Vexi/Lint.md`.
    func fileName(for id: UUID) -> String? {
        vault?.files[id]?.lastPathComponent
    }

    // Moves a memory's note to the Bin.
    func delete(_ id: UUID) {
        try? vault?.trash(id)
        reload(force: true)
    }

    // Brings a replaced memory back from Memories/Old.
    func restore(_ id: UUID) {
        try? vault?.restore(id)
        reload(force: true)
    }

    // Moves every memory note to the Bin.
    func forgetEverything() {
        reload()
        try? vault?.trashAll()
        reload(force: true)
    }

    func showInFinder(_ id: UUID) {
        guard let url = vault?.files[id] else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // Opens in Obsidian when it's installed and the folder is a vault; otherwise in Finder.
    func openFolder() {
        guard let folder, let vault else { return }
        let isVault = FileManager.default.fileExists(atPath: folder.appending(path: ".obsidian").path)
        if isVault,
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: "md.obsidian") != nil,
           let path = vault.vexiFolder.path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "obsidian://open?path=\(path)") {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([vault.vexiFolder])
        }
    }
}
