import Foundation
import KeychainKit

/// 轻量设置存储：站点域名、底部栏目配置。
/// TMDb API Key 这类敏感数据存系统 Keychain，不留在 UserDefaults 明文 plist 里。
final class SettingsStore {
    private let defaults: UserDefaults
    private let keychain = KeychainStore(service: "com.caojun.webfilm.tmdb")
    private static let tmdbAccount = "tmdb_api_key"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateLegacyTmdbKey()
    }

    var baseUrl: String {
        get { defaults.string(forKey: Key.baseUrl) ?? Self.defaultBaseUrl }
        set { defaults.set(newValue, forKey: Key.baseUrl) }
    }

    /// 局域网历史同步服务开关（NID 在 HistorySyncService，这里只做读取兼容）。
    var lanSyncEnabled: Bool {
        get { defaults.bool(forKey: Key.lanSyncEnabled) }
        set { defaults.set(newValue, forKey: Key.lanSyncEnabled) }
    }

    var navCacheJson: String {
        get { defaults.string(forKey: Key.navJson) ?? "" }
        set { defaults.set(newValue, forKey: Key.navJson) }
    }

    var navCacheBase: String {
        get { defaults.string(forKey: Key.navBase) ?? "" }
        set { defaults.set(newValue, forKey: Key.navBase) }
    }

    /// 加载遮罩毛玻璃不透明度，0 完全透明，1 完全材质；默认 0.55。
    var loadingGlassOpacity: Float {
        get {
            if defaults.object(forKey: Key.loadingGlassOpacity) == nil { return 0.55 }
            return min(max(Float(defaults.double(forKey: Key.loadingGlassOpacity)), 0), 1)
        }
        set {
            defaults.set(Double(min(max(newValue, 0), 1)), forKey: Key.loadingGlassOpacity)
        }
    }

    /// 浮层背景透明度，0 ~ 1。
    var overlayAlpha: Float {
        get {
            if defaults.object(forKey: Key.navAlpha) == nil { return 0.82 }
            return min(max(Float(defaults.double(forKey: Key.navAlpha)), 0), 1)
        }
        set { defaults.set(Double(min(max(newValue, 0), 1)), forKey: Key.navAlpha) }
    }

    var navOrder: String {
        get { defaults.string(forKey: Key.navOrder) ?? "" }
        set { defaults.set(newValue, forKey: Key.navOrder) }
    }

    var navSelected: String {
        get { defaults.string(forKey: Key.navSelected) ?? "" }
        set { defaults.set(newValue, forKey: Key.navSelected) }
    }

    var navSelectionTouched: Bool {
        get { defaults.bool(forKey: Key.navTouched) }
        set { defaults.set(newValue, forKey: Key.navTouched) }
    }

    /// TMDb API Key：只从 Keychain 读取。
    var tmdbApiKey: String {
        get { storedTmdbApiKey }
        set { storedTmdbApiKey = newValue }
    }

    /// 设置里保存的密钥（Keychain）。
    var storedTmdbApiKey: String {
        get {
            if let value = try? keychain.readString(account: Self.tmdbAccount), !value.isEmpty {
                return value
            }
            return ""
        }
        set {
            _ = saveTmdbApiKey(newValue)
        }
    }

    /// 保存 TMDb Key 到 Keychain；成功返回 true，空字符串会删除条目。
    @discardableResult
    func saveTmdbApiKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try keychain.saveString(trimmed, account: Self.tmdbAccount)
            defaults.removeObject(forKey: Key.tmdbKey)
            return true
        } catch {
            return false
        }
    }

    /// 把旧版本明文存在 UserDefaults 里的 TMDb Key 迁移进 Keychain。
    private func migrateLegacyTmdbKey() {
        keychain.migrateFromDefaults(
            legacyKey: Key.tmdbKey,
            account: Self.tmdbAccount,
            defaults: defaults
        )
    }

    func saveNavConfig(order: [String], selected: Set<String>) {
        navOrder = order.joined(separator: "\n")
        navSelected = selected.joined(separator: "\n")
    }

    func saveNav(baseUrl: String, json: String) {
        navCacheJson = json
        navCacheBase = baseUrl
    }

    func clearNav() {
        defaults.removeObject(forKey: Key.navJson)
        defaults.removeObject(forKey: Key.navBase)
        defaults.removeObject(forKey: Key.navOrder)
        defaults.removeObject(forKey: Key.navSelected)
        defaults.removeObject(forKey: Key.navTouched)
    }

    enum Key {
        static let baseUrl = "webfilm.base_url"
        static let navJson = "webfilm.nav_json"
        static let navBase = "webfilm.nav_base"
        static let navAlpha = "webfilm.nav_alpha"
        static let loadingGlassOpacity = "webfilm.loading_glass_opacity"
        static let navOrder = "webfilm.nav_order"
        static let navSelected = "webfilm.nav_selected"
        static let navTouched = "webfilm.nav_touched"
        static let tmdbKey = "webfilm.tmdb_api_key"
        static let lanSyncEnabled = "webfilm.lan_sync_enabled"
    }

    static let defaultBaseUrl = "https://www.1cbh.cc"

    /// 规范化用户输入的域名；不合法时返回 nil。
    static func normalize(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return nil }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "https://\(value)"
        }
        while value.hasSuffix("/") { value.removeLast() }
        guard let comps = URLComponents(string: value),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host?.lowercased(),
              !host.isEmpty, host.contains(".") else {
            return nil
        }
        return value
    }

    /// 取根域名，例如 https://www.1cbh.cc/a -> 1cbh.cc
    static func rootDomain(_ url: String) -> String {
        let host = URLComponents(string: url)?.host?.lowercased() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
