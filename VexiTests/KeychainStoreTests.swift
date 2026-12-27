import Foundation
import Security
import Testing

// The Keychain wrapper, using a test-only service name so the user's real OpenRouter key
// is never read or touched. Skipped where the machine has no usable Keychain.
final class KeychainStoreTests {
    private var store: KeychainStore!

    init() throws {
        store = KeychainStore(service: "com.joerey.vexi.tests.keychain.\(UUID().uuidString)", account: "api-key")
        do {
            try store.deleteThrowing()
        } catch KeychainError.status(let status) {
            try Test.cancel("No usable Keychain here (status \(status))")
        }
    }

    deinit {
        try? store?.deleteThrowing()
        store = nil
    }

    private func saveOrSkip(_ secret: String) throws {
        do {
            try store.saveThrowing(secret)
        } catch KeychainError.status(let status)
            where [errSecInteractionNotAllowed, errSecNoSuchKeychain, errSecNotAvailable, errSecMissingEntitlement].contains(status) {
            try Test.cancel("No usable Keychain here (status \(status))")
        }
    }

    @Test func testSaveReadReplaceDelete() throws {
        #expect(try store.readThrowing() == nil)
        try saveOrSkip("sk-first")
        #expect(try store.readThrowing() == "sk-first")
        try saveOrSkip("sk-second")
        #expect(store.read() == "sk-second", "Saving again replaces the key")
        #expect(store.delete())
        #expect(store.read() == nil)
        #expect(store.delete(), "Deleting a missing key is fine")
    }

    @Test func testTheAppUsesItsOwnServiceName() {
        #expect(KeychainStore().service == "com.joerey.vexi.openrouter")
        #expect(store.service != KeychainStore.openRouterService, "Tests never touch the real key")
    }

    @Test func testInMemoryStoreForUITests() {
        let memory = InMemorySecretStore("fake")
        #expect(memory.read() == "fake")
        memory.save("other")
        #expect(memory.read() == "other")
        memory.delete()
        #expect(memory.read() == nil)
    }
}
