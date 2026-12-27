import Foundation
import Testing

final class MemoryVaultTests {
    private var root: URL!
    private var vault: MemoryVault!

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "VexiVaultTest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        vault = MemoryVault(root: root)
        // Delete instead of using the real Bin.
        vault.moveToBin = { try FileManager.default.removeItem(at: $0) }
        try vault.prepare()
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        vault = nil
        root = nil
    }

    @Test func testPrepareCreatesOnlyTheVexiSubfolder() throws {
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(contents == ["Nissling"])
        #expect(FileManager.default.fileExists(atPath: vault.memoriesFolder.path))
        let readme = try String(contentsOf: vault.vexiFolder.appending(path: "README.md"), encoding: .utf8)
        #expect(readme.contains("Delete this whole `Nissling` folder"))
        #expect(vault.isReachable)
    }

    @Test func testWrittenNotesLoadBackAndJunkIsIgnored() throws {
        let note = MemoryNote(text: "Prefers tea.", category: .preference, source: "s")
        let url = try vault.write(note)
        #expect(url.lastPathComponent == "Prefers tea.md")
        try Data("Shopping list".utf8).write(to: vault.memoriesFolder.appending(path: "Shopping.md"))
        try Data("not markdown".utf8).write(to: vault.memoriesFolder.appending(path: "image.png"))

        let first = try vault.load()
        #expect(first.notes == [note])
        #expect(first.changed)
        #expect(!(try vault.load().changed), "Nothing changed since the last load")
    }

    @Test func testUpdatingKeepsTheSameFileAndEditsArePickedUp() throws {
        var note = MemoryNote(text: "Lives in Leeds.", category: .fact, source: "s")
        let url = try vault.write(note)
        _ = try vault.load()
        note.text = "Lives in York."
        // /var is a symlink to /private/var, so compare resolved paths.
        #expect(try vault.write(note).resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path, "An update rewrites the same file")

        let edited = note.markdown().replacingOccurrences(of: "Lives in York.", with: "Lives in York, near the Minster.")
        try Data(edited.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        let reloaded = try vault.load()
        #expect(reloaded.changed)
        #expect((reloaded.notes.first?.text) == "Lives in York, near the Minster.")
    }

    @Test func testTrashRemovesOnlyVexiNotes() throws {
        let first = MemoryNote(text: "Prefers tea.", category: .preference, source: "s")
        let second = MemoryNote(text: "Owns a bike.", category: .fact, source: "s")
        try vault.write(first)
        try vault.write(second)
        let other = vault.memoriesFolder.appending(path: "My own note.md")
        try Data("Not a memory".utf8).write(to: other)
        _ = try vault.load()

        try vault.trash(first.id)
        #expect(try vault.load().notes == [second])
        try vault.trashAll()
        #expect(try vault.load().notes == [])
        #expect(FileManager.default.fileExists(atPath: other.path), "Files that aren't memories are left alone")
    }

    @Test func testSyncedLocationsAreRecognised() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(MemoryVault.isSyncedLocation(home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Vault")))
        #expect(MemoryVault.isSyncedLocation(home.appending(path: "Library/CloudStorage/Dropbox/Vault")))
        #expect(!MemoryVault.isSyncedLocation(home.appending(path: "Documents/Vault")))
    }

    @Test func testMissingFolderIsNotReachable() throws {
        try FileManager.default.removeItem(at: root)
        #expect(!vault.isReachable)
    }

    @Test func testSupersedeMovesToOldWithoutOverwritingAndIsNotLoaded() throws {
        let old = MemoryNote(text: "Lives in Leeds.", category: .fact, source: "s", evidence: "Leeds")
        let new = MemoryNote(text: "Lives in York.", category: .fact, source: "s", evidence: "York")
        try vault.write(old)
        try vault.write(new)
        _ = try vault.load()
        // A file with the same name is already in Old.
        try FileManager.default.createDirectory(at: vault.oldFolder, withIntermediateDirectories: true)
        let clash = vault.oldFolder.appending(path: "Lives in Leeds.md")
        try Data("earlier".utf8).write(to: clash)

        try vault.supersede(old.id, by: new.id)

        #expect(try String(contentsOf: clash, encoding: .utf8) == "earlier")
        let moved = vault.oldFolder.appending(path: "Lives in Leeds 2.md")
        let parsed = try #require(MemoryNote.parse(String(contentsOf: moved, encoding: .utf8)))
        #expect(parsed.id == old.id)
        #expect(parsed.supersededBy == new.id)
        #expect(try vault.load().notes == [new])
    }

    @Test func testRestoreBringsBackTheOldNoteWithMarkCleared() throws {
        let old = MemoryNote(text: "Lives in Leeds.", category: .fact, source: "s")
        let new = MemoryNote(text: "Lives in York.", category: .fact, source: "s")
        try vault.write(old)
        try vault.write(new)
        _ = try vault.load()
        try vault.supersede(old.id, by: new.id)

        try vault.restore(old.id)

        let loaded = try vault.load().notes
        #expect(Set(loaded.map(\.id)) == [old.id, new.id])
        #expect((loaded.first { $0.id == old.id }?.supersededBy) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.oldFolder.path).isEmpty)
    }

    @Test func testTrashAllAlsoEmptiesOld() throws {
        let old = MemoryNote(text: "Lives in Leeds.", category: .fact, source: "s")
        let new = MemoryNote(text: "Lives in York.", category: .fact, source: "s")
        try vault.write(old)
        try vault.write(new)
        _ = try vault.load()
        try vault.supersede(old.id, by: new.id)

        try vault.trashAll()

        #expect(try vault.load().notes == [])
        #expect(try FileManager.default.contentsOfDirectory(atPath: vault.oldFolder.path).isEmpty)
    }

    @Test func testNewNoteCarriesEvidenceAndReadmeMentionsOld() throws {
        let note = MemoryNote(text: "Lives in York.", category: .fact, source: "s", evidence: "I moved to York")
        try vault.write(note)
        #expect((try vault.load().notes.first?.evidence) == "I moved to York")
        #expect(MemoryVault.readme.contains("Memories/Old"))
    }
}
