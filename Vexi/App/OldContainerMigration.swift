import Foundation

// One-time copy of Vexi's data from its old sandbox container into the places an
// unsandboxed Vexi reads. Copies only what is missing, never overwrites, never deletes.
// If macOS refuses to read the old container, nothing is marked done, so the next
// launch tries again.
enum OldContainerMigration {
    static let doneKey = "migratedFromContainer"

    enum Outcome: Equatable {
        // Copied, or nothing was there to copy.
        case done
        // macOS refused to read the old container; tried again next launch.
        case blocked
    }

    static func run(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                    defaults: UserDefaults = .standard) -> Outcome {
        if defaults.bool(forKey: doneKey) { return .done }
        let old = home.appending(path: "Library/Containers/com.joerey.vexi/Data", directoryHint: .isDirectory)
        // No old container: write nothing, so a new install still has empty settings and gets its first run.
        guard FileManager.default.fileExists(atPath: old.path) else { return .done }
        do {
            let plist = old.appending(path: "Library/Preferences/com.joerey.vexi.plist")
            for (key, value) in try savedSettings(at: plist) ?? [:] where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            try copyMissing(from: old.appending(path: "Library/Application Support", directoryHint: .isDirectory),
                            to: home.appending(path: "Library/Application Support", directoryHint: .isDirectory))
        } catch {
            return .blocked
        }
        defaults.set(true, forKey: doneKey)
        return .done
    }

    // The old settings, or nil when the old container had none.
    static func savedSettings(at url: URL) throws -> [String: Any]? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as NSError where isMissing(error) {
            return nil
        }
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    // Copies each file the destination lacks; a folder that isn't there is skipped.
    static func copyMissing(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let children: [URL]
        do {
            children = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])
        } catch let error as NSError where isMissing(error) {
            return
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for child in children {
            let target = destination.appending(path: child.lastPathComponent)
            if try child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try copyMissing(from: child, to: target)
            } else if !fm.fileExists(atPath: target.path) {
                try fm.copyItem(at: child, to: target)
            }
        }
    }

    private static func isMissing(_ error: NSError) -> Bool {
        error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
    }
}
