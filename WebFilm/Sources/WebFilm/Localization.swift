import Foundation

/// 文案查表：读取项目 Resources/<语言>.lproj/Localizable.strings，
/// 缺 key 或缺翻译时回退到代码里的中文默认值。
enum L10n {
    private static let table: [String: String] = loadTable()

    private static func loadTable() -> [String: String] {
        let fm = FileManager.default
        let resourcesDir: URL
        if let env = ProcessInfo.processInfo.environment["WEBFILM_RESOURCES"], !env.isEmpty {
            resourcesDir = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            // 直接运行 .build/release/WebFilm 时优先找当前目录的 Resources（开发调试用）
            let cwdResources = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
                .appendingPathComponent("Resources", isDirectory: true)
            if fm.fileExists(atPath: cwdResources.appendingPathComponent("zh-Hans.lproj").path) {
                resourcesDir = cwdResources
            } else {
                resourcesDir = (Bundle.main.resourceURL ?? URL(fileURLWithPath: fm.currentDirectoryPath))
            }
        }

        let preferred = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? ["zh-Hans"]
        var candidates: [String] = []
        for raw in preferred {
            let lang = normalizeLanguage(raw)
            if !candidates.contains(lang) { candidates.append(lang) }
        }
        if !candidates.contains("zh-Hans") { candidates.append("zh-Hans") }

        var merged: [String: String] = [:]
        // 先加载默认中文，再让用户语言覆盖
        for lang in candidates.reversed() {
            let url = resourcesDir
                .appendingPathComponent("\(lang).lproj", isDirectory: true)
                .appendingPathComponent("Localizable.strings")
            guard let dict = NSDictionary(contentsOf: url) as? [String: Any] else { continue }
            for (key, value) in dict {
                if let text = value as? String {
                    merged[key] = text
                }
            }
        }
        return merged
    }

    private static func normalizeLanguage(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("zh-hans") || lower.hasPrefix("zh-cn") || lower == "zh" { return "zh-Hans" }
        if lower.hasPrefix("en") { return "en" }
        return raw
    }

    static func L(_ key: String, _ fallback: String) -> String {
        table[key] ?? fallback
    }

    static func LF(_ key: String, _ fallback: String, _ args: CVarArg...) -> String {
        let format = L(key, fallback)
        return String(format: format, locale: Locale.current, arguments: args)
    }
}

func L(_ key: String, _ fallback: String) -> String {
    L10n.L(key, fallback)
}

func LF(_ key: String, _ fallback: String, _ args: CVarArg...) -> String {
    let format = L10n.L(key, fallback)
    return String(format: format, locale: Locale.current, arguments: args)
}
