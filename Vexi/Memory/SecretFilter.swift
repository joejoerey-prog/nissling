import Foundation

// Blocks secrets from memory in code, not by trusting the model: passwords, keys and
// tokens, private keys, card numbers, bank details and one-time codes. A memory that
// trips any check is dropped entirely. It is deliberately cautious.
enum SecretFilter {
    static let secretWords: Set<String> = [
        "password", "passwords", "passcode", "passcodes", "passwd", "otp", "iban", "cvv", "cvc", "apikey",
    ]

    static let secretPhrases = [
        "pin number", "pin code", "api key", "secret key", "access token", "auth token", "bearer token",
        "private key", "one time code", "verification code", "2fa code", "sort code", "account number",
        "security code", "recovery code", "seed phrase",
    ]

    static let tokenPrefixes = ["sk-", "sk_", "ghp_", "gho_", "github_pat_", "xoxb-", "xoxp-", "akia", "aiza"]

    static func containsSecret(_ text: String) -> Bool {
        let words = text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        if words.contains(where: secretWords.contains) { return true }
        let normalised = " " + words.joined(separator: " ") + " "
        if secretPhrases.contains(where: { normalised.contains(" \($0) ") }) { return true }
        return containsCardNumber(text) || containsKeyLikeToken(text) || containsSortCode(text)
    }

    // 13–19 digits, optionally grouped by single spaces or hyphens, passing the Luhn check.
    static func containsCardNumber(_ text: String) -> Bool {
        var digits: [Int] = []
        var lastWasSeparator = false
        for character in text {
            if character.isASCII, let digit = character.wholeNumberValue {
                digits.append(digit)
                lastWasSeparator = false
            } else if (character == " " || character == "-"), !digits.isEmpty, !lastWasSeparator {
                lastWasSeparator = true
            } else {
                if isCardNumber(digits) { return true }
                digits.removeAll()
                lastWasSeparator = false
            }
        }
        return isCardNumber(digits)
    }

    static func isCardNumber(_ digits: [Int]) -> Bool {
        guard (13...19).contains(digits.count) else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset.isMultiple(of: 2) {
                sum += digit
            } else {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            }
        }
        return sum.isMultiple(of: 10)
    }

    // Long strings mixing letters and digits, or well-known key prefixes.
    static func containsKeyLikeToken(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        return tokens.contains { token in
            let lower = token.lowercased()
            let hasLetter = token.contains(where: \.isLetter)
            let hasDigit = token.contains(where: \.isNumber)
            if token.count >= 24, hasLetter, hasDigit { return true }
            return token.count >= 16 && tokenPrefixes.contains { lower.hasPrefix($0) }
        }
    }

    // A UK sort code written as 12-34-56.
    static func containsSortCode(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { token in
            let characters = Array(token.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "-"))))
            guard characters.count == 8 else { return false }
            return characters.enumerated().allSatisfy { index, character in
                index == 2 || index == 5 ? character == "-" : character.isNumber
            }
        }
    }
}
