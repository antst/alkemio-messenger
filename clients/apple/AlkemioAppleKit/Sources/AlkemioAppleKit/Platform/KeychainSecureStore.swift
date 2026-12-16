import AlkemioFFI
import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(Security)
import Security
#endif

/// Apple Keychain-backed implementation of `FfiSecureStore` (`service = "io.alkem.messenger"`).
///
/// Stores OAuth access/refresh token bundles using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
/// so background sync and push notification extensions can access tokens without iCloud Keychain leakage.
/// Enforces single-writer ownership both in-process (`writerScopeId()`) and across OS processes
/// via an exclusive non-blocking `flock` on the per-service lock file.
public final class KeychainSecureStore: FfiSecureStore, @unchecked Sendable {
    public let service: String
    private let accessGroup: String?
    private let lock = NSLock()
    private var lockFd: Int32 = -1

    public init(service: String = "io.alkem.messenger", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    deinit {
        #if canImport(Darwin)
        if lockFd >= 0 {
            close(lockFd)
            lockFd = -1
        }
        #endif
    }

    /// Scoped strictly by `service` (NOT `accessGroup`): on Apple platforms an omitted
    /// `kSecAttrAccessGroup` searches all accessible groups (including the default group),
    /// so keying both the in-process lease and the cross-process `flock` by `service`
    /// guarantees overlapping implicit-group and explicit-group queries contend on the
    /// exact same single-writer lock.
    public func writerScopeId() -> String? {
        "keychain:\(service)"
    }

    private func ensureCrossProcessLock() throws {
        #if canImport(Darwin)
        lock.lock()
        defer { lock.unlock() }
        if lockFd >= 0 {
            return
        }
        let baseDir =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let safeService = service.replacingOccurrences(of: "/", with: "_")
        let lockDir = baseDir.appendingPathComponent(safeService, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: lockDir, withIntermediateDirectories: true)
        } catch {
            throw FfiError.Storage(
                message: "Failed to create Keychain lock directory: \(error.localizedDescription)"
            )
        }
        // Preserve the original lock filename across the `amsg` -> `alkemio` rename so old and
        // new builds sharing Keychain service `io.alkem.messenger` contend on the same OS flock.
        let lockURL = lockDir.appendingPathComponent(".amsg-keychain.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw FfiError.Storage(
                message: "Failed to open Keychain writer lock (errno \(errno))"
            )
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            close(fd)
            throw FfiError.Storage(
                message: "Keychain service \(service) is already locked by another process (errno \(err))"
            )
        }
        lockFd = fd
        #endif
    }

    public func get(key: String) throws -> String? {
        #if canImport(Security)
        try ensureCrossProcessLock()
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
        try ensureCrossProcessLock()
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
        try ensureCrossProcessLock()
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

    public func writerScopeId() -> String? {
        "memory:\(ObjectIdentifier(self).hashValue)"
    }
}
