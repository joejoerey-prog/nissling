import Foundation
import Security

// Somewhere to keep the OpenRouter API key. The app uses the Keychain; UI tests use an
// in-memory store so they never touch the user's Keychain.
protocol SecretStore: AnyObject, Sendable {
    func read() -> String?
    @discardableResult func save(_ secret: String) -> Bool
    @discardableResult func delete() -> Bool
}

enum KeychainError: Error, Equatable {
    case status(OSStatus)
}

// One generic password in the macOS Keychain. The key is never written to preferences,
// files or logs.
final class KeychainStore: SecretStore, @unchecked Sendable {
    static let openRouterService = "com.joerey.vexi.openrouter"

    let service: String
    let account: String

    init(service: String = KeychainStore.openRouterService, account: String = "api-key") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func read() -> String? {
        try? readThrowing()
    }

    func readThrowing() throws -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError.status(status) }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func save(_ secret: String) -> Bool {
        (try? saveThrowing(secret)) != nil
    }

    // Replaces any existing key.
    func saveThrowing(_ secret: String) throws {
        let data = Data(secret.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError.status(update) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    @discardableResult
    func delete() -> Bool {
        (try? deleteThrowing()) != nil
    }

    func deleteThrowing() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
    }
}

// The UI tests' stand-in for the Keychain; forgotten when Vexi quits.
final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var secret: String?

    init(_ secret: String? = nil) {
        self.secret = secret
    }

    func read() -> String? {
        lock.withLock { secret }
    }

    @discardableResult
    func save(_ secret: String) -> Bool {
        lock.withLock { self.secret = secret }
        return true
    }

    @discardableResult
    func delete() -> Bool {
        lock.withLock { secret = nil }
        return true
    }
}
