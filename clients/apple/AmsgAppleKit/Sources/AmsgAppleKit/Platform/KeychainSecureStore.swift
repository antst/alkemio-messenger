import AmsgFFI
import Foundation
#if canImport(Security)
import Security
#endif

/// Apple Keychain-backed implementation of `FfiSecureStore` (`service = "io.alkem.messenger"`).
///
/// Stores OAuth access/refresh token bundles using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
/// so background sync and push notification extensions can access tokens without iCloud Keychain leakage.
public final class KeychainSecureStore: FfiSecureStore, @unchecked Sendable {
    public let service: String
    private let accessGroup: String?

    public init(service: String = "io.alkem.messenger", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func get(key: String) throws -> String? {
        #if canImport(Security)
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw FfiError.Storage(message: "Keychain read failed (OSStatus \(status))")
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw FfiError.Storage(message: "Keychain value for \(key) is not valid UTF-8")
        }
        return value
        #else
        throw FfiError.Storage(message: "Security framework unavailable on this platform")
        #endif
    }

    public func set(key: String, value: String) throws {
        #if canImport(Security)
        guard let data = value.data(using: .utf8) else {
            throw FfiError.Storage(message: "Failed to encode secret as UTF-8")
        }

        let query = baseQuery(for: key)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw FfiError.Storage(message: "Keychain update failed (OSStatus \(updateStatus))")
        }

        var addQuery = query
        for (k, v) in attributes {
            addQuery[k] = v
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            // Concurrent first-insert of the same key (e.g. `amsg.auth.session.head`):
            // retry update once so `set` stays idempotent under shared Keychain access.
            let retryStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard retryStatus == errSecSuccess else {
                throw FfiError.Storage(message: "Keychain retry update failed (OSStatus \(retryStatus))")
            }
            return
        }
        guard addStatus == errSecSuccess else {
            throw FfiError.Storage(message: "Keychain insert failed (OSStatus \(addStatus))")
        }
        #else
        throw FfiError.Storage(message: "Security framework unavailable on this platform")
        #endif
    }

    public func delete(key: String) throws {
        #if canImport(Security)
        let status = SecItemDelete(baseQuery(for: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FfiError.Storage(message: "Keychain delete failed (OSStatus \(status))")
        }
        #else
        throw FfiError.Storage(message: "Security framework unavailable on this platform")
        #endif
    }

    #if canImport(Security)
    private func baseQuery(for key: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        #if os(macOS)
        // Required on macOS for `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` to take
        // effect (otherwise SecItem defaults to the legacy file-based Keychain and ignores
        // data-protection accessibility attributes).
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
    #endif
}

/// Thread-safe in-memory `FfiSecureStore` for unit tests and SwiftUI previews.
public final class InMemorySecureStore: FfiSecureStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func get(key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[key]
    }

    public func set(key: String, value: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values[key] = value
    }

    public func delete(key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        values.removeValue(forKey: key)
    }
}
