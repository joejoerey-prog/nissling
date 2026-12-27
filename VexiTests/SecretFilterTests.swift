import Testing

struct SecretFilterTests {
    @Test(arguments: [
        "My password is hunter2",
        "Work passcode is 4821",
        "PIN code for the door is 1234",
        "API key is abc",
        "Uses the access token for GitHub",
        "Has a private key in Downloads",
        "-----BEGIN RSA PRIVATE KEY-----",
        "Card 4242 4242 4242 4242",
        "Card number 4242-4242-4242-4242",
        "4242424242424242",
        "Sort code 12-34-56",
        "Account number is on the statement",
        "IBAN GB29 NWBK",
        "One-time code was 552013",
        "Key sk-proj1234567890abcdef",
        "Token ghp_1234567890abcdefghij",
        "Uses q8Zr2LmX9vT4kW7pN3sB6yH1 for the server",
    ])
    func testBlocksEveryKindOfSecret(secret: String) {
        #expect(SecretFilter.containsSecret(secret), "Should block: \(secret)")
    }

    @Test(arguments: [
        "Prefers British spelling.",
        "Was born in 1990.",
        "Lives near 221B Baker Street.",
        "Has 2 cats called Pip and Moss.",
        "Working on Nissling version 0.1.0.",
        "Uses a passport photo booth near work.",
        "Drinks tea at 4 pm.",
        "Phone ends in 4321.",
        "Order 12345678901234 was late.",  // 14 digits, fails the Luhn check
    ])
    func testOrdinaryFactsPass(fact: String) {
        #expect(!SecretFilter.containsSecret(fact), "Should allow: \(fact)")
    }

    @Test func testLuhnCheck() {
        #expect(SecretFilter.isCardNumber([4, 2, 4, 2, 4, 2, 4, 2, 4, 2, 4, 2, 4, 2, 4, 2]))
        #expect(!SecretFilter.isCardNumber([4, 2, 4, 2, 4, 2, 4, 2, 4, 2, 4, 2, 4, 2, 4, 3]))
        #expect(!SecretFilter.isCardNumber([1, 2, 3, 4]), "Too short to be a card")
    }
}
