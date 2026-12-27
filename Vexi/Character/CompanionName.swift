import Foundation

// Milestone 21e: what the companion is called. The app is called Nissling; this is the name
// the user gives the character. A name that is missing or invalid is "Nissling".
enum CompanionName {
    static let defaultName = "Nissling"
    static let maxLength = 20
    // A family emoji is one character of 7 scalars; this stops a character built from endless
    // combining marks.
    static let maxScalarsPerCharacter = 12

    // The trimmed name when it has 1 to 20 characters and no control, format, line or
    // paragraph separator characters, except the emoji joiner (so it cannot break a line of a
    // prompt or hide text); otherwise nil.
    static func validated(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...maxLength).contains(name.count), !name.contains(where: { $0.unicodeScalars.count > maxScalarsPerCharacter }) else { return nil }
        for scalar in name.unicodeScalars {
            // The zero-width joiner stays: emoji such as a family are built from it.
            if scalar.value == 0x200D { continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned:
                return nil
            default:
                continue
            }
        }
        // A name made only of joiners would be invisible.
        guard name.unicodeScalars.contains(where: { $0.value != 0x200D }) else { return nil }
        return name
    }

    // Used for every read, including a value that came from an import or was edited by hand.
    static func resolved(_ raw: String?) -> String {
        raw.flatMap(validated) ?? defaultName
    }

    // Tells the model what "Nissling" means in the notes it is given once the companion has
    // another name. Empty for the default name, so an unchanged companion's prompts do not change.
    static func appNote(for name: String) -> String {
        name == defaultName
            ? ""
            : " The app you live in is called Nissling, so \"Nissling\" in the notes below means that app, not you."
    }
}

// The app was called Vexi. A `Vexi` folder that already exists stays in use, so no data moves.
enum AppFolder {
    static func name(in parent: URL?, suffix: String = "") -> String {
        let old = "Vexi" + suffix
        guard let parent, FileManager.default.fileExists(atPath: parent.appending(path: old).path) else {
            return "Nissling" + suffix
        }
        return old
    }

    static func url(in parent: URL, suffix: String = "") -> URL {
        parent.appending(path: name(in: parent, suffix: suffix), directoryHint: .isDirectory)
    }
}
