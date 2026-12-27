import Foundation

// Milestone 21: how the companion looks. The egg is the original and the default. The
// look is read once at launch (Milestone 21a); the picker comes in 21d.
enum CharacterLook: String, CaseIterable, Sendable {
    case egg
    case dachshund
    case cat

    static let defaultLook: CharacterLook = .egg

    // UI tests pass `--vexi-look dachshund` or `cat`. It is honoured only with the isolated test
    // preferences, so it can never change the user's real setting.
    static let launchArgument = "--vexi-look"

    var displayName: String {
        switch self {
        case .egg: "Egg"
        case .dachshund: "Dachshund"
        case .cat: "Cat"
        }
    }

    // What VoiceOver says for the companion, with the name the user gave it (Milestone 21e).
    func accessibilityLabel(name: String) -> String {
        "\(name), a \(promptDescription) companion"
    }

    var accessibilityLabel: String { accessibilityLabel(name: CompanionName.defaultName) }

    // How the companion is described to the model and to VoiceOver. The egg's words are the
    // original ones.
    var promptDescription: String {
        switch self {
        case .egg: "translucent glass"
        case .dachshund: "brown dachshund"
        case .cat: "black and white cat"
        }
    }

    static func requested(in arguments: [String]) -> CharacterLook? {
        guard let flag = arguments.firstIndex(of: launchArgument), flag + 1 < arguments.count else { return nil }
        return CharacterLook(rawValue: arguments[flag + 1])
    }
}
