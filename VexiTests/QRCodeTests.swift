import Foundation
import Testing

// Milestone 11e: reading a QR code on screen. Pure rules; no capture happens here.
struct QRCodeTests {
    @Test(arguments: ["read the QR code", "scan this qr", "What does the QR code say?", "what's in this qr code?",
                        "qr code on my screen", "what\u{2019}s in this QR code"])
    func testQuestionsAboutReadingAQRCode(message: String) {
        #expect(QRCode.isQuestion(message), Comment(rawValue: message))
    }

    @Test(arguments: ["make me a qr code", "generate a QR code for my site", "what's on my screen", "hello",
                        "the qrstuvw thing", "scan this document", "what is a QR code?",
                        "are qr codes safe"])
    func testOtherMessagesAreNotQRQuestions(message: String) {
        #expect(!QRCode.isQuestion(message), Comment(rawValue: message))
    }

    @Test func testNoCode() {
        #expect(QRCode.reply(codes: [], appName: "Safari") == "No QR code in Safari's front window. Make it bigger or bring it to the front.")
    }

    @Test func testOneLinkIsNeverOpened() {
        #expect(QRCode.reply(codes: ["https://example.com/a"], appName: "Safari") == "It's a link: https://example.com/a\nI won't open it. Copy it if you trust it.")
    }

    @Test func testOneTextCode() {
        #expect(QRCode.reply(codes: ["WIFI:S:home;;"], appName: "Safari") == "The QR code says: WIFI:S:home;;")
    }

    @Test func testSeveralCodesAreNumbered() {
        #expect(QRCode.reply(codes: ["one", "two"], appName: "Safari") == "I found 2 QR codes:\n1. one\n2. two")
    }
}
