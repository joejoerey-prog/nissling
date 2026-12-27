import AppKit
import Foundation

// Milestone 14c: the only two things Vexi ever writes to Mail. A reply draft is saved (never
// sent) and a message is flagged. There is no call to send, delete or move, and none may be
// added here. Mail is never started: if it's closed the call throws before any script runs.
protocol MailWriting: Sendable {
    // Saves a reply to the message with this Message-ID (no brackets) into Drafts.
    func saveReplyDraft(messageID: String, body: String) async throws
    func flag(messageID: String) async throws
}

struct MailAppWriter: MailWriting {
    // The Message-ID and the body come from mail and the model, so they are never pasted into
    // this text. They reach the handlers below as parameters of a subroutine event. The script
    // has no command that sends, deletes or moves mail.
    static let scriptSource = """
        on findMessage(theID)
          tell application id "com.apple.mail"
            with timeout of 30 seconds
              set found to (messages of inbox whose message id is theID)
              if (count of found) > 0 then return item 1 of found
              repeat with acc in accounts
                repeat with mb in mailboxes of acc
                  try
                    set found to (messages of mb whose message id is theID)
                    if (count of found) > 0 then return item 1 of found
                  end try
                end repeat
              end repeat
            end timeout
          end tell
          error "message not found" number -20003
        end findMessage

        on draftExists(theID)
          tell application id "com.apple.mail"
            with timeout of 30 seconds
              set ds to messages of drafts mailbox
              repeat with i from 1 to count of ds
                set d to item i of ds
                try
                  if (content of header "in-reply-to" of d) contains theID then return true
                end try
              end repeat
            end timeout
          end tell
          return false
        end draftExists

        on saveReplyDraft(theID, theBody)
          set m to my findMessage(theID)
          tell application id "com.apple.mail"
            with timeout of 60 seconds
              set r to reply m opening window false
              set content of r to theBody
              save r
              delay 5
              close r
            end timeout
          end tell
          repeat 10 times
            if my draftExists(theID) then return true
            delay 1
          end repeat
          error "draft not seen in Drafts" number -20001
        end saveReplyDraft

        on isFlagged(theID)
          set m to my findMessage(theID)
          tell application id "com.apple.mail"
            with timeout of 30 seconds
              return flagged status of m
            end timeout
          end tell
        end isFlagged

        on setFlag(theID)
          set m to my findMessage(theID)
          tell application id "com.apple.mail"
            with timeout of 30 seconds
              set flagged status of m to true
            end timeout
          end tell
          delay 2
        end setFlag

        on flagMessage(theID)
          my setFlag(theID)
          if my isFlagged(theID) then return true
          my setFlag(theID)
          if my isFlagged(theID) then return true
          error "flag not set" number -20002
        end flagMessage
        """

    // Script error numbers of our own, written out in the script above.
    static let notFound = -20003
    static let draftMissing = -20001
    static let flagNotSet = -20002

    let isMailRunning: @Sendable () async -> Bool
    // Calls one handler with string parameters; replaced in tests so no script runs.
    let perform: @Sendable (_ handler: String, _ arguments: [String]) throws -> Void

    init(isMailRunning: @escaping @Sendable () async -> Bool = CombinedMailSource.mailIsRunning,
         perform: @escaping @Sendable (String, [String]) throws -> Void = MailAppWriter.callHandler) {
        self.isMailRunning = isMailRunning
        self.perform = perform
    }

    func saveReplyDraft(messageID: String, body: String) async throws {
        // AppleScript's `return` is a carriage return.
        let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r")
        try await run("savereplydraft", [messageID, text], messageID: messageID)
    }

    func flag(messageID: String) async throws {
        try await run("flagmessage", [messageID], messageID: messageID)
    }

    private func run(_ handler: String, _ arguments: [String], messageID: String) async throws {
        guard !messageID.isEmpty else { throw CalendarMailError.mailMessageNotFound }
        // `tell application` starts Mail when it's closed, so this comes before any script.
        guard await isMailRunning() else { throw CalendarMailError.mailNotRunning }
        let perform = perform
        try await MailScriptQueue.run { try perform(handler, arguments) }
    }

    // Compiles the fixed source and calls one handler through a subroutine event.
    static func callHandler(_ handler: String, _ arguments: [String]) throws {
        guard let script = NSAppleScript(source: scriptSource) else { throw CalendarMailError.mailFailed(0) }
        var error: NSDictionary?
        guard script.compileAndReturnError(&error) else { throw mapped(error) }
        let event = NSAppleEventDescriptor(eventClass: fourCC("ascr"), eventID: fourCC("psbr"),
                                           targetDescriptor: NSAppleEventDescriptor.currentProcess(),
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: handler), forKeyword: fourCC("snam"))
        let list = NSAppleEventDescriptor.list()
        for (index, argument) in arguments.enumerated() { list.insert(NSAppleEventDescriptor(string: argument), at: index + 1) }
        event.setParam(list, forKeyword: fourCC("----"))
        var failure: NSDictionary?
        script.executeAppleEvent(event, error: &failure)
        if failure != nil { throw mapped(failure) }
    }

    private static func mapped(_ error: NSDictionary?) -> CalendarMailError {
        guard let number = error?[NSAppleScript.errorNumber] as? Int else { return .mailFailed(0) }
        return number == notFound ? .mailMessageNotFound : MailAppSource.mailError(forScriptNumber: number)
    }

    private static func fourCC(_ code: String) -> FourCharCode {
        code.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
    }
}
