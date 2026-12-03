import Foundation
import Security

final class KeychainManager {
    static let shared = KeychainManager()

    private let service = "com.drivemountapp.ios.keychain"
    private let configAccount = "rclone_config_content"
    private let selectedRemoteAccount = "selected_remote_name"

    private init() {}

    func saveRcloneConfig(_ content: String) throws {
        try saveString(content, account: configAccount)
    }

    func loadRcloneConfig() throws -> String? {
        try loadString(account: configAccount)
    }

    func deleteRcloneConfig() throws {
        try deleteItem(account: configAccount)
    }

    func saveSelectedRemote(_ remoteName: String) throws {
        try saveString(remoteName, account: selectedRemoteAccount)
    }

    func loadSelectedRemote() -> String? {
        try? loadString(account: selectedRemoteAccount)
    }

    func deleteSelectedRemote() {
        try? deleteItem(account: selectedRemoteAccount)
    }

    func saveSecureData(_ data: Data, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            if addStatus != errSecSuccess {
                throw AppError.keychainFailure(addStatus)
            }
            return
        }

        throw AppError.keychainFailure(updateStatus)
    }

    func loadSecureData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw AppError.keychainFailure(status)
        }
        return item as? Data
    }

    func deleteSecureData(account: String) {
        try? deleteItem(account: account)
    }

    private func saveString(_ value: String, account: String) throws {
        guard let data = value.data(using: .utf8) else {
            throw AppError.emptyConfig
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            if addStatus != errSecSuccess {
                throw AppError.keychainFailure(addStatus)
            }
            return
        }

        throw AppError.keychainFailure(updateStatus)
    }

    private func loadString(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw AppError.keychainFailure(status)
        }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    private func deleteItem(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw AppError.keychainFailure(status)
        }
    }
}
