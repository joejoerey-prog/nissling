import Foundation
import Testing

struct ConversationTests {
    @Test func testStreamedReplyBuildsUpInOneMessage() {
        var conversation = Conversation()
        conversation.addUserMessage("hello")
        conversation.startReply()
        conversation.appendToReply("Oh, ")
        conversation.appendToReply("you again.")
        conversation.endReply()
        #expect(conversation.messages == [
            ChatMessage(role: .user, content: "hello"),
            ChatMessage(role: .assistant, content: "Oh, you again."),
        ])
    }

    @Test func testEmptyReplyIsDroppedAndClearEmptiesEverything() {
        var conversation = Conversation()
        conversation.addUserMessage("hello")
        conversation.startReply()
        conversation.endReply()
        #expect(conversation.messages == [ChatMessage(role: .user, content: "hello")])
        conversation.clear()
        #expect(conversation.messages.isEmpty)
    }

    @Test func testContextStartsWithSystemPromptAndSkipsEmptyMessages() {
        var conversation = Conversation()
        conversation.addUserMessage("hello")
        conversation.startReply()
        let context = conversation.contextMessages(systemPrompt: "be Nissling")
        #expect(context == [
            ChatMessage(role: .system, content: "be Nissling"),
            ChatMessage(role: .user, content: "hello"),
        ])
    }

    @Test func testContextKeepsTheMostRecentMessagesAndStartsWithTheUser() {
        var conversation = Conversation()
        for index in 0..<15 {
            conversation.addUserMessage("question \(index)")
            conversation.startReply()
            conversation.appendToReply("answer \(index)")
        }
        let context = conversation.contextMessages(systemPrompt: "s")
        #expect(context.count == Conversation.maxContextMessages + 1)
        #expect(context[1] == ChatMessage(role: .user, content: "question 5"))
        #expect(context.last == ChatMessage(role: .assistant, content: "answer 14"))
    }

    @Test func testContextNeverStartsWithAnAssistantMessage() {
        var conversation = Conversation()
        conversation.addUserMessage(String(repeating: "x", count: Conversation.maxContextCharacters))
        conversation.startReply()
        conversation.appendToReply("short answer")
        conversation.addUserMessage("follow-up")
        let context = conversation.contextMessages(systemPrompt: "s")
        #expect(context == [
            ChatMessage(role: .system, content: "s"),
            ChatMessage(role: .user, content: "follow-up"),
        ])
    }

    @Test func testNewestMessageIsSentEvenIfOverBudget() {
        var conversation = Conversation()
        let huge = String(repeating: "y", count: Conversation.maxContextCharacters + 10)
        conversation.addUserMessage(huge)
        let context = conversation.contextMessages(systemPrompt: "s")
        #expect(context.last == ChatMessage(role: .user, content: huge))
    }

    // D4: a reply written with recalled memories is marked, so it stays out of cloud context.
    @Test func testReplyWithRecalledMemoriesIsKeptOutOfCloudOnly() {
        var conversation = Conversation()
        conversation.addUserMessage("one")
        conversation.startReply()
        conversation.appendToReply("plain reply")
        conversation.endReply()
        conversation.addUserMessage("two")
        conversation.startReply()
        conversation.appendToReply("reply using a memory")
        conversation.endReply()
        conversation.excludeLastMessageFromCloud(role: .assistant)
        conversation.addUserMessage("three")

        #expect(conversation.contextMessages(systemPrompt: "s", forCloud: true).map(\.content) == ["s", "one", "plain reply", "two", "three"])
        #expect(conversation.contextMessages(systemPrompt: "s").map(\.content) == ["s", "one", "plain reply", "two", "reply using a memory", "three"])
    }

    // MARK: Local memory must not reach the cloud after switching (D4)
    // These drive Conversation the way ChatSession.streamReply and acceptNoteSuggestion do;
    // ChatSessionTests drives the real ChatSession.

    // (a) A local reply written with a recalled memory is marked, so a later cloud request drops it.
    @Test func testRecalledMemoryReplyIsKeptOutOfALaterCloudRequest() {
        var conversation = Conversation()
        conversation.addUserMessage("What tea do I like?")
        conversation.startReply()
        conversation.appendToReply("You love jasmine tea from Kyoto.")
        conversation.endReply()
        // streamReply: recalledMemories == true marks the reply.
        conversation.excludeLastMessageFromCloud(role: .assistant)
        conversation.addUserMessage("and what else is nice?")
        let cloud = conversation.contextMessages(systemPrompt: "cloud prompt", forCloud: true)
        #expect(!cloud.contains { $0.content.contains("jasmine") }, "Local reply leaked to cloud")
        #expect((cloud.last?.content) == "and what else is nice?")
    }

    // The same chat with the reply NOT marked would leak: shows the mark is what protects it.
    @Test func testUnmarkedLocalReplyWouldReachTheCloud() {
        var conversation = Conversation()
        conversation.addUserMessage("What tea do I like?")
        conversation.addAssistantMessage("You love jasmine tea from Kyoto.")
        conversation.addUserMessage("and what else is nice?")
        let cloud = conversation.contextMessages(systemPrompt: "cloud prompt", forCloud: true)
        #expect(cloud.contains { $0.content.contains("jasmine") })
    }

    // (b) Accepting a note fact only saves a memory and adds a MemoryNotice: no chat message is
    // added, so cloud context built from the conversation never holds the fact.
    @Test func testAcceptingANoteFactAddsNothingToCloudContext() {
        var conversation = Conversation()
        conversation.addUserMessage("hello")
        conversation.addAssistantMessage("hi")
        let before = conversation.contextMessages(systemPrompt: "p", forCloud: true)
        // acceptNoteSuggestion: memory.save + notices.append, conversation untouched.
        conversation.addUserMessage("next")
        let after = conversation.contextMessages(systemPrompt: "p", forCloud: true)
        #expect(after.dropLast() == before[...])
    }

    // An exchange marked by learning is dropped from cloud context, the later message is kept.
    @Test func testExcludedExchangeIsKeptOutOfCloudContext() {
        var conversation = Conversation()
        conversation.addUserMessage("I moved to Leeds")
        conversation.addAssistantMessage("Noted.")
        conversation.addUserMessage("what is nice there?")
        conversation.excludeExchange(endingAt: 2)

        #expect(conversation.contextMessages(systemPrompt: "s", forCloud: true).map(\.content) == ["s", "what is nice there?"])
        #expect(conversation.contextMessages(systemPrompt: "s").map(\.content) == ["s", "I moved to Leeds", "Noted.", "what is nice there?"])
    }

    // Out-of-range positions change nothing.
    @Test func testExcludeExchangeOutOfRangeChangesNothing() {
        var conversation = Conversation()
        conversation.addUserMessage("hello")
        conversation.addAssistantMessage("hi")
        let before = conversation.contextMessages(systemPrompt: "s", forCloud: true)
        conversation.excludeExchange(endingAt: 1)
        conversation.excludeExchange(endingAt: 99)
        #expect(!conversation.hasCloudExcludedMessages)
        #expect(conversation.contextMessages(systemPrompt: "s", forCloud: true) == before)
    }

    // The "left out of the cloud" notice can sit between the user's message and the reply.
    @Test func testExcludeExchangeSkipsANoticeBetweenTheUserMessageAndTheReply() {
        var conversation = Conversation()
        conversation.addUserMessage("earlier question")
        conversation.addAssistantMessage("earlier answer")
        conversation.addUserMessage("I keep a green kayak")
        conversation.addAssistantMessage("(left out of the cloud)", excludedFromCloud: true)
        conversation.startReply()
        conversation.appendToReply("Nice kayak.")
        conversation.endReply()
        conversation.excludeExchange(endingAt: conversation.messages.count)
        #expect(conversation.messages.map(\.excludedFromCloud) == [false, false, true, true, true])
    }
}
