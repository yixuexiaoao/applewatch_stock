import Foundation
#if canImport(Security)
import Security
#endif

/// Well-known secret storage keys (never written to `UserDefaults` or diagnostic logs).
public enum KeychainKey: String, CaseIterable, Sendable {
    case serverToken = "server_token"
    case twelveDataAPIKey = "twelve_data_api_key"
    case finnhubAPIKey = "finnhub_api_key"
}

/// Errors raised by `SecretStore` implementations.
public enum SecretStoreError: Error, Sendable, Equatable {
    case encodingFailed
    case unhandledStatus(Int32)
    case platformUnsupported
}

/// Abstraction for secure credential storage.
public protocol SecretStore: Sendable {
    func save(_ value: String, forKey key: String) throws
    func load(forKey key: String) throws -> String?
    func delete(forKey key: String) throws
}

public extension SecretStore {
    func save(_ value: String, for key: KeychainKey) throws {
        try save(value, forKey: key.rawValue)
    }

    func load(for key: KeychainKey) throws -> String? {
        try load(forKey: key.rawValue)
    }

    func delete(for key: KeychainKey) throws {
        try delete(forKey: key.rawValue)
    }
}

/// Ephemeral thread-safe secret store for isolated unit tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init(initial: [String: String] = [:]) {
        self.storage = initial
    }

    public func save(_ value: String, forKey key: String) throws {
        lock.lock()
        storage[key] = value
        lock.unlock()
    }

    public func load(forKey key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    public func delete(forKey key: String) throws {
        lock.lock()
        storage.removeValue(forKey: key)
        lock.unlock()
    }
}

/// Apple Keychain-backed credential storage using `kSecClassGenericPassword`.
/// Stores secrets locally per device (`AfterFirstUnlockThisDeviceOnly`) without assuming Keychain Sharing entitlements.
public final class KeychainStore: SecretStore, @unchecked Sendable {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "com.marketwrist.secrets", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func save(_ value: String, forKey key: String) throws {
        #if canImport(Security)
        guard let encoded = value.data(using: .utf8) else {
            throw SecretStoreError.encodingFailed
        }

        var query = baseQuery(forKey: key)
        query[kSecValueData as String] = encoded
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(query as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }
        if addStatus == errSecDuplicateItem {
            let matchQuery = baseQuery(forKey: key)
            let updates: [String: Any] = [
                kSecValueData as String: encoded,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updates as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw SecretStoreError.unhandledStatus(updateStatus)
            }
            return
        }
        throw SecretStoreError.unhandledStatus(addStatus)
        #else
        throw SecretStoreError.platformUnsupported
        #endif
    }

    public func load(forKey key: String) throws -> String? {
        #if canImport(Security)
        var query = baseQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw SecretStoreError.unhandledStatus(status)
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw SecretStoreError.encodingFailed
        }
        return value
        #else
        throw SecretStoreError.platformUnsupported
        #endif
    }

    public func delete(forKey key: String) throws {
        #if canImport(Security)
        let query = baseQuery(forKey: key)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw SecretStoreError.unhandledStatus(status)
        #else
        throw SecretStoreError.platformUnsupported
        #endif
    }

    #if canImport(Security)
    private func baseQuery(forKey key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
    #endif
}
