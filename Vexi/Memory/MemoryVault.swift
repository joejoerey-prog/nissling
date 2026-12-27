import Foundation

// Reads and writes memory notes in the Vexi/Memories subfolder of the folder the user
// chose. Writes are atomic, deletions move notes to the Bin, and nothing outside the
// Vexi subfolder is touched.
final class MemoryVault {
    let root: URL
    var vexiFolder: URL { AppFolder.url(in: root) }
    var memoriesFolder: URL { vexiFolder.appending(path: "Memories", directoryHint: .isDirectory) }
    // Replaced facts are kept here, never overwritten. load() only reads the top level of
    // Memories, so notes in Old are not memories.
    var oldFolder: URL { memoriesFolder.appending(path: "Old", directoryHint: .isDirectory) }
    // Milestone 6b: where the history archive's day notes go. Beside Memories, never inside
    // it, so history notes can't be read, listed or deleted as memories.
    var historyFolder: URL { vexiFolder.appending(path: "History", directoryHint: .isDirectory) }

    // The file holding each memory, by id.
    private(set) var files: [UUID: URL] = [:]
    // Parsed notes by file name, reused while a file's modification date is unchanged.
    private var cache: [String: (modified: Date, note: MemoryNote?)] = [:]
    // Moves a file to the Bin. Unit tests replace it so they don't fill the user's Bin.
    var moveToBin: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    static let readme = """
    # Nissling's memory

    Nissling, the desktop companion, keeps what it learns about you here: one note per fact in `Memories/`.

    - Edit a note and Nissling uses your version.
    - Delete a note and Nissling forgets it.
    - Delete this whole `Nissling` folder to remove Nissling's memory entirely.
    - Facts that changed are kept in `Memories/Old`.

    Nissling writes only inside this folder and never sends these notes anywhere except your local Ollama model.

    """

    init(root: URL) {
        self.root = root
    }

    // The chosen folder must still exist, and not be in the Bin.
    var isReachable: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
            && !root.path.contains("/.Trash/")
    }

    // Creates Vexi/Memories and the README inside the chosen folder if they're missing.
    func prepare() throws {
        try FileManager.default.createDirectory(at: memoriesFolder, withIntermediateDirectories: true)
        let readmeURL = vexiFolder.appending(path: "README.md")
        if !FileManager.default.fileExists(atPath: readmeURL.path) {
            try Data(Self.readme.utf8).write(to: readmeURL, options: .atomic)
        }
    }

    // Reads every note, re-parsing only files whose modification date changed.
    // `changed` is false when the notes are exactly as they were at the last load.
    func load() throws -> (notes: [MemoryNote], changed: Bool) {
        let urls = try FileManager.default.contentsOfDirectory(
            at: memoriesFolder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ).filter { $0.pathExtension.lowercased() == "md" }

        var changed = Set(cache.keys) != Set(urls.map(\.lastPathComponent))
        var nextCache: [String: (modified: Date, note: MemoryNote?)] = [:]
        var nextFiles: [UUID: URL] = [:]
        var notes: [MemoryNote] = []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = url.lastPathComponent
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let note: MemoryNote?
            if let cached = cache[name], cached.modified == modified {
                note = cached.note
            } else {
                note = (try? String(contentsOf: url, encoding: .utf8)).flatMap(MemoryNote.parse)
                changed = true
            }
            nextCache[name] = (modified, note)
            // A note copied in Obsidian keeps its id; the first copy wins.
            if let note, nextFiles[note.id] == nil {
                nextFiles[note.id] = url
                notes.append(note)
            }
        }
        cache = nextCache
        files = nextFiles
        return (notes, changed)
    }

    // Overwrites the note's existing file, or creates a new one named after the fact.
    @discardableResult
    func write(_ note: MemoryNote) throws -> URL {
        let url: URL
        if let existing = files[note.id] {
            url = existing
        } else {
            let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: memoriesFolder.path)) ?? []))
            url = memoriesFolder.appending(path: MemoryNote.fileName(for: note.text, existing: names))
        }
        try Data(note.markdown().utf8).write(to: url, options: .atomic)
        files[note.id] = url
        return url
    }

    // Moves one memory's note to the Bin.
    func trash(_ id: UUID) throws {
        guard let url = files[id] else { return }
        try moveToBin(url)
        files[id] = nil
        cache[url.lastPathComponent] = nil
    }

    // Moves a replaced memory to Memories/Old, marked with the note that replaced it.
    // Moved first, then rewritten, so the old fact is never lost or overwritten.
    func supersede(_ id: UUID, by newID: UUID) throws {
        guard let url = files[id],
              var note = (try? String(contentsOf: url, encoding: .utf8)).flatMap(MemoryNote.parse) else { return }
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        let destination = try move(url, to: oldFolder, text: note.text)
        files[id] = nil
        cache[url.lastPathComponent] = nil
        note.supersededBy = newID
        try Data(note.markdown().utf8).write(to: destination, options: .atomic)
    }

    // Brings a note back from Memories/Old with its replacement mark cleared.
    func restore(_ id: UUID) throws {
        let urls = (try? FileManager.default.contentsOfDirectory(at: oldFolder, includingPropertiesForKeys: nil)) ?? []
        for url in urls where url.pathExtension.lowercased() == "md" {
            guard var note = (try? String(contentsOf: url, encoding: .utf8)).flatMap(MemoryNote.parse),
                  note.id == id else { continue }
            note.supersededBy = nil
            try Data(note.markdown().utf8).write(to: url, options: .atomic)
            _ = try move(url, to: memoriesFolder, text: note.text)
            return
        }
    }

    // Moves a file into a folder under a name that isn't taken there.
    private func move(_ url: URL, to folder: URL, text: String) throws -> URL {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        let destination = folder.appending(path: MemoryNote.fileName(for: text, existing: names))
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }

    // Moves every Vexi memory note, and every replaced one in Old, to the Bin. Other files
    // in the folder are left alone.
    func trashAll() throws {
        for id in Array(files.keys) {
            try trash(id)
        }
        let old = (try? FileManager.default.contentsOfDirectory(at: oldFolder, includingPropertiesForKeys: nil)) ?? []
        for url in old where url.pathExtension.lowercased() == "md" {
            try moveToBin(url)
        }
    }

    // iCloud Drive and File Provider locations (Dropbox, OneDrive and similar) sync.
    static func isSyncedLocation(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
    }
}
