import Foundation
import Security
import CryptoKit

enum KeychainFailure: Error, LocalizedError {
    case status(OSStatus)
    case malformed

    var errorDescription: String? {
        switch self {
        case .status(let code): return "钥匙串操作失败（\(code)）。"
        case .malformed: return "钥匙串中的数据无法读取。"
        }
    }
}

enum Keychain {
    static func read(_ service: String, _ account: String) throws -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainFailure.status(status) }
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw KeychainFailure.malformed
        }
        return text
    }

    static func write(_ value: String, service: String, account: String) throws {
        let data = Data(value.utf8)
        let base: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let changes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(base as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var create = base
            create.merge(changes) { _, new in new }
            status = SecItemAdd(create as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainFailure.status(status) }
    }

    static func delete(_ service: String, _ account: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainFailure.status(status) }
    }
}

enum Secrets {
    private static let githubService = "com.zerolost.qqbotconsole.github"
    private static let qqService = "com.zerolost.qqbotconsole.qq"
    private static let githubAccount = "pat"

    static func githubToken() throws -> String? {
        try Keychain.read(githubService, githubAccount)
    }

    static func saveGitHubToken(_ token: String) throws {
        try Keychain.write(token, service: githubService, account: githubAccount)
    }

    static func clearGitHubToken() throws {
        try Keychain.delete(githubService, githubAccount)
    }

    static func appSecret(appID: String) throws -> String? {
        guard !appID.isEmpty else { return nil }
        return try Keychain.read(qqService, "secret." + appID)
    }

    static func saveAppSecret(_ secret: String, appID: String) throws {
        try Keychain.write(secret, service: qqService, account: "secret." + appID)
    }

    static func clearAppSecret(appID: String) throws {
        guard !appID.isEmpty else { return }
        try Keychain.delete(qqService, "secret." + appID)
    }

    static func groupOpenID(appID: String) throws -> String? {
        guard !appID.isEmpty else { return nil }
        return try Keychain.read(qqService, "group." + appID)
    }

    static func saveGroupOpenID(_ openID: String, appID: String) throws {
        try Keychain.write(openID, service: qqService, account: "group." + appID)
    }

    static func clearGroupOpenID(appID: String) throws {
        guard !appID.isEmpty else { return }
        try Keychain.delete(qqService, "group." + appID)
    }

    static func fingerprint(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.prefix(3).map { String(format: "%02X", $0) }.joined()
    }
}
