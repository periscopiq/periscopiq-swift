#if canImport(Security)
import Foundation
import Security

/// App-private storage reached only through the Cohort consent and deletion paths.
struct CohortStorage: SecuredSeam {
    private func query(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.periscopiq.swift",
            kSecAttrAccount as String: key,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    func storeData(_ data: Data, forKey key: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let match = query(for: key)
        let status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(match.merging(attributes) { _, value in value } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func data(forKey key: String) throws -> Data? {
        var match = query(for: key)
        match[kSecReturnData as String] = true
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(match as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return item as? Data
    }

    func deleteData(forKey key: String) throws {
        let status = SecItemDelete(query(for: key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw StorageError(status: status) }
    }

    private struct StorageError: Error {
        let status: OSStatus
    }
}
#endif
