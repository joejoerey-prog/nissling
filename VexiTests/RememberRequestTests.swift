import Testing

struct RememberRequestTests {
    @Test(arguments: [
        "remember my favourite colour is green",
        "Remember that my favourite colour is green",
        "please remember I have a dentist on Friday",
        "Nissling, remember that I like tea.",
        "can you remember my dog is called Pip",
    ])
    func testAFactToKeepIsARequest(_ message: String) {
        #expect(RememberRequest.isRequest(message))
    }

    @Test(arguments: [
        "do you remember my favourite colour?",
        "remember when we talked about tea?",
        "remember what I said yesterday",
        "remember me",
        "remember",
        "what do you remember about me",
        "I can't remember the name of that film",
        "",
    ])
    func testOtherMessagesAreNotRequests(_ message: String) {
        #expect(!RememberRequest.isRequest(message))
    }
}
