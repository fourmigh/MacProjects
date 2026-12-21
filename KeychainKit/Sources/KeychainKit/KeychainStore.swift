import Foundation
import Security

/// Keychain 读写错误。
public enum KeychainError: Error, Equatable, Sendable {
    /// Security 框架返回的非成功状态码（errSecItemNotFound 不会作为错误抛出）。
    case osStatus(OSStatus)
    /// Keychain 里的数据无法按 UTF-8 解码。
    case invalidUTF8
}

/// 通用 Keychain 封装：按 `service` + `account` 读写 generic password。
///
/// 每个应用用自己的 bundle id 作为 service 前缀，例如
/// `KeychainStore(service: "com.caojun.webfilm.tmdb")`，
/// 底层保存在系统登录钥匙串（`~/Library/Keychains/login.keychain-db`）。
public struct KeychainStore: Sendable {
    public let service: String

    public init(service: String) {
        self.service = service
    }

    /// 读取字符串；不存在时返回 nil。
    public func readString(account: String) throws -> String? {
        guard let data = try readData(account: account) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidUTF8
        }
        return text
    }

    /// 读取原始数据；不存在时返回 nil。
    public func readData(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.osStatus(status) }
        return result as? Data
    }

    /// 保存字符串；空字符串等价于删除。
    public func saveString(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        if data.isEmpty {
            try delete(account: account)
            return
        }
        try saveData(data, account: account)
    }

    /// 保存原始数据；空数据等价于删除。
    public func saveData(_ data: Data, account: String) throws {
        if data.isEmpty {
            try delete(account: account)
            return
        }
        let query = baseQuery(account: account)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.osStatus(addStatus) }
            return
        }
        throw KeychainError.osStatus(updateStatus)
    }

    /// 删除条目；条目不存在视为成功。
    public func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        throw KeychainError.osStatus(status)
    }

    /// 条目是否存在（不读取内容）。
    public func contains(account: String) -> Bool {
        var query = baseQuery(account: account)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }

    /// 把 UserDefaults 里旧的明文值迁移进 Keychain。
    ///
    /// - Keychain 已有值时不覆盖，只清理旧值；
    /// - Keychain 没有值时尝试写入，写入成功才删除 UserDefaults 里的旧值；
    /// - 返回是否已清理掉旧值（用于判断迁移是否完成）。
    @discardableResult
    public func migrateFromDefaults(
        legacyKey: String,
        account: String,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard let legacy = defaults.string(forKey: legacyKey), !legacy.isEmpty else {
            return true
        }
        do {
            if try readString(account: account) == nil {
                try saveString(legacy, account: account)
            }
            defaults.removeObject(forKey: legacyKey)
            return true
        } catch {
            return false
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
