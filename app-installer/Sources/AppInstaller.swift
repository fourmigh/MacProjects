import Cocoa
import CryptoKit

// MARK: - 本地化

/// 取本地化文案；key 缺失时回退到代码里的中文默认值。
func L(_ key: String, _ fallback: String) -> String {
    Bundle.main.localizedString(forKey: key, value: fallback, table: nil)
}

/// 取带位置参数（%1$@、%2$d 等）的本地化文案，并按当前语言格式化。
func LF(_ key: String, _ fallback: String, _ arguments: CVarArg...) -> String {
    String(format: L(key, fallback), locale: Locale.current, arguments: arguments)
}

// MARK: - app.json 模型

enum PlistValue: Codable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
    case array([PlistValue])
    case dictionary([String: PlistValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: PlistValue].self) {
            self = .dictionary(value)
        } else if let value = try? container.decode([PlistValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: L("error.unsupportedPlistType", "不支持的 Info.plist 值类型")
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .dictionary(let value): try container.encode(value)
        }
    }

    var anyValue: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .array(let value): return value.map { $0.anyValue }
        case .dictionary(let value): return value.mapValues { $0.anyValue }
        }
    }
}

struct AppManifest: Codable {
    let appName: String
    let bundleId: String
    let executable: String?
    let version: String?
    let buildVersion: String?
    let minSystemVersion: String?
    let entry: [String]
    let env: [String: String]?
    let infoPlist: [String: PlistValue]?
    let resources: [String]?
    let setup: [String]?
    let ready: [String]?
    let alwaysRunSetup: Bool?
    /// 为 true 时直接把 entry 的可执行文件复制进 App 包（而不是生成启动脚本），
    /// 适用于需要作为真正 .app 运行才能正常显示菜单栏图标等功能的应用。
    let bundleExecutable: Bool?
}

// MARK: - 错误与工具

struct BuildError: LocalizedError {
    enum Kind: Equatable {
        case missingManifest
        case other
    }

    let kind: Kind
    let message: String

    init(_ message: String, kind: Kind = .other) {
        self.message = message
        self.kind = kind
    }

    var errorDescription: String? { message }
}

func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// 双引号内的 shell 转义，用于需要保留 `$APP_RESOURCES` 展开的 env 值。
func shellDoubleQuoteEscape(_ value: String) -> String {
    value
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "$", with: "\\$")
        .replacingOccurrences(of: "`", with: "\\`")
}

func isValidEnvName(_ name: String) -> Bool {
    guard let first = name.unicodeScalars.first else { return false }
    let isLetter: (Unicode.Scalar) -> Bool = { scalar in
        (scalar.value >= 65 && scalar.value <= 90) ||
        (scalar.value >= 97 && scalar.value <= 122) ||
        scalar == "_"
    }
    guard isLetter(first) else { return false }
    return name.unicodeScalars.dropFirst().allSatisfy { scalar in
        isLetter(scalar) || (scalar.value >= 48 && scalar.value <= 57)
    }
}

// MARK: - 子进程执行

enum ProcessRunner {
    struct Result {
        let status: Int32
        let output: String
    }

    static func run(
        executable: String,
        arguments: [String],
        cwd: URL?,
        log: ((String) -> Void)? = nil
    ) throws -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd = cwd {
            process.currentDirectoryURL = cwd
        }

        var environment = ProcessInfo.processInfo.environment
        let defaultPath = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = environment["PATH"], !existing.isEmpty {
            environment["PATH"] = defaultPath + ":" + existing
        } else {
            environment["PATH"] = defaultPath
        }
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()

        let handle = pipe.fileHandleForReading
        var collected = ""
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                let line = String(decoding: lineData, as: UTF8.self) + "\n"
                collected += line
                log?(line)
            }
        }
        if !buffer.isEmpty {
            let line = String(decoding: buffer, as: UTF8.self) + "\n"
            collected += line
            log?(line)
        }

        process.waitUntilExit()
        return Result(status: process.terminationStatus, output: collected)
    }
}

// MARK: - 构建戳与源码指纹

struct BuildInfo: Codable {
    let sourceFingerprint: String
    let projectPath: String
    let appName: String
    let bundleId: String
    let builtAt: String
}

func computeSourceFingerprint(projectURL: URL) -> String {
    let fm = FileManager.default
    let rootURL = projectURL.standardizedFileURL
    let excludedDirectories: Set<String> = [
        ".git", ".venv", "venv", "__pycache__", "models", "node_modules", ".build", "dist", "build"
    ]
    let excludedSuffixes = [".md", ".log", ".pyc", ".app"]

    // Swift Package 通过本地 path 依赖的共享库（含传递依赖）也要纳入指纹，
    // 否则共享库改动后宿主应用不会显示“代码比 App 新”。
    var roots: [(prefix: String, url: URL)] = [("", rootURL)]
    let packageRegex = try? NSRegularExpression(pattern: #"\.package\s*\(\s*path\s*:\s*"([^"]+)""#)
    var scanIndex = 0
    while scanIndex < roots.count {
        let current = roots[scanIndex]
        scanIndex += 1
        let packageFile = current.url.appendingPathComponent("Package.swift")
        guard let text = try? String(contentsOf: packageFile, encoding: .utf8),
              let regex = packageRegex else { continue }
        let ns = text as NSString
        var newDeps: [URL] = []
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match, match.numberOfRanges > 1 else { return }
            let relative = ns.substring(with: match.range(at: 1))
            let depURL = URL(fileURLWithPath: relative, relativeTo: current.url).standardizedFileURL
            newDeps.append(depURL)
        }
        for depURL in newDeps {
            if !roots.contains(where: { $0.url.path == depURL.path }) {
                roots.append((depURL.lastPathComponent + "/", depURL))
            }
        }
    }

    var files: [(relativePath: String, url: URL)] = []
    var seenPaths = Set<String>()
    for root in roots {
        let rootPath = root.url.path
        guard let enumerator = fm.enumerator(
            at: root.url,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { continue }
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                if excludedDirectories.contains(name) || url.pathExtension == "app" {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            if excludedDirectories.contains(name) { continue }
            let lowerName = name.lowercased()
            if excludedSuffixes.contains(where: { lowerName.hasSuffix($0) }) { continue }
            if !seenPaths.insert(url.path).inserted { continue }
            let relativePath = root.prefix + String(url.path.dropFirst(rootPath.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            files.append((relativePath, url))
        }
    }

    files.sort { $0.relativePath < $1.relativePath }
    var hasher = SHA256()
    for file in files {
        hasher.update(data: Data(file.relativePath.utf8))
        hasher.update(data: Data([0]))
        if let data = try? Data(contentsOf: file.url) {
            hasher.update(data: data)
        }
        hasher.update(data: Data([0]))
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

// MARK: - 集中打包器

enum AppBuilder {
    static func readManifest(projectURL: URL) throws -> AppManifest {
        let manifestURL = projectURL.appendingPathComponent("app.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw BuildError(
                LF("error.noManifest", "目录里没有 app.json：%1$@", projectURL.path),
                kind: .missingManifest
            )
        }
        do {
            let data = try Data(contentsOf: manifestURL)
            return try JSONDecoder().decode(AppManifest.self, from: data)
        } catch {
            throw BuildError(LF("error.manifestParse", "app.json 解析失败：%1$@", error.localizedDescription))
        }
    }

    static func validate(_ manifest: AppManifest) throws {
        func checkName(_ value: String, field: String) throws {
            guard !value.isEmpty,
                  value != ".",
                  value != "..",
                  !value.hasPrefix("."),
                  !value.contains("/"),
                  !value.contains(":") else {
                throw BuildError(LF("error.invalidField", "app.json 的 %1$@ 不合法：%2$@", field, value))
            }
        }
        try checkName(manifest.appName, field: "appName")
        let executable = manifest.executable ?? manifest.appName
        try checkName(executable, field: "executable")
        guard !manifest.bundleId.isEmpty, !manifest.bundleId.contains(where: { $0.isWhitespace }) else {
            throw BuildError(LF("error.invalidBundleId", "app.json 的 bundleId 不合法：%1$@", manifest.bundleId))
        }
        guard let firstEntry = manifest.entry.first, !firstEntry.isEmpty else {
            throw BuildError(L("error.missingEntry", "app.json 缺少 entry"))
        }
        if manifest.bundleExecutable == true && manifest.entry.count != 1 {
            throw BuildError(L(
                "error.bundleExecutableSingleEntry",
                "app.json 设置 bundleExecutable 时，entry 只能包含一个可执行文件路径"
            ))
        }
        for key in (manifest.env ?? [:]).keys {
            guard isValidEnvName(key) else {
                throw BuildError(LF("error.invalidEnvName", "app.json 的 env 变量名不合法：%1$@", key))
            }
        }
        for path in manifest.ready ?? [] {
            guard !path.isEmpty, !path.hasPrefix("/") else {
                throw BuildError(
                    LF("error.readyPathNotRelative", "app.json 的 ready 路径必须是项目内相对路径：%1$@", path)
                )
            }
        }
        for script in manifest.setup ?? [] {
            guard !script.isEmpty, !script.hasPrefix("/") else {
                throw BuildError(
                    LF("error.setupPathNotRelative", "app.json 的 setup 路径必须是项目内相对路径：%1$@", script)
                )
            }
        }
        for path in manifest.resources ?? [] {
            guard !path.isEmpty, !path.hasPrefix("/") else {
                throw BuildError(
                    LF("error.resourcePathNotRelative", "app.json 的 resources 路径必须是项目内相对路径：%1$@", path)
                )
            }
        }
    }

    private static func makeLauncher(manifest: AppManifest, projectURL: URL) -> String {
        let rootPath = projectURL.path
        let executable = manifest.executable ?? manifest.appName

        var lines = [
            "#!/bin/sh",
            "set -e",
            "APP_DIR=\"$(cd \"$(dirname \"$0\")/..\" && pwd)\"",
            "APP_RESOURCES=\"$APP_DIR/Resources\"",
            "export APP_RESOURCES",
            "ROOT=\(shellQuote(rootPath))",
            "cd \"$ROOT\""
        ]

        for (key, rawValue) in (manifest.env ?? [:]).sorted(by: { $0.key < $1.key }) {
            let value = rawValue.replacingOccurrences(of: "{ROOT}", with: rootPath)
            if value.contains("{APP_RESOURCES}") {
                let escaped = value
                    .components(separatedBy: "{APP_RESOURCES}")
                    .map(shellDoubleQuoteEscape)
                    .joined(separator: "${APP_RESOURCES}")
                lines.append("export \(key)=\"\(escaped)\"")
            } else {
                lines.append("export \(key)=\(shellQuote(value))")
            }
        }

        var arguments = manifest.entry
        let first = arguments.removeFirst()
        let entryPath = first.hasPrefix("/") ? first : rootPath + "/" + first
        var command = "exec \(shellQuote(entryPath))"
        for argument in arguments {
            command += " \(shellQuote(argument))"
        }
        command += " \"$@\""
        lines.append(command)

        _ = executable
        return lines.joined(separator: "\n") + "\n"
    }

    /// 查找固定的本地代码签名证书（优先环境变量 CODESIGN_IDENTITY，其次默认证书），找不到返回 nil。
    private static func resolveSignIdentity() -> String? {
        if let identity = ProcessInfo.processInfo.environment["CODESIGN_IDENTITY"], !identity.isEmpty {
            return identity
        }
        guard let result = try? ProcessRunner.run(
            executable: "/usr/bin/security",
            arguments: ["find-identity", "-v", "-p", "codesigning"],
            cwd: nil
        ), result.status == 0 else { return nil }
        for line in result.output.split(separator: "\n") {
            guard let start = line.firstIndex(of: "\""),
                  let end = line.lastIndex(of: "\""),
                  start < end else { continue }
            let name = String(line[line.index(after: start)..<end])
            if name == "Caojun Local Code Signing" {
                return name
            }
        }
        return nil
    }

    private static func terminateRunningApp(bundleId: String, log: (String) -> Void) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        guard !running.isEmpty else { return }
        for app in running {
            log(LF("log.terminatingRunning", "==> 退出正在运行的 %1$@\n", app.localizedName ?? bundleId))
            app.terminate()
        }
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && running.contains(where: { !$0.isTerminated }) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        for app in running where !app.isTerminated {
            app.forceTerminate()
        }
    }

    static func install(
        projectURL: URL,
        repoRoot: URL,
        log: @escaping (String) -> Void,
        status: @escaping (String) -> Void
    ) throws -> URL {
        let fm = FileManager.default
        let projectURL = projectURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: projectURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw BuildError(LF("error.projectNotFound", "项目目录不存在：%1$@", projectURL.path))
        }

        let manifest = try readManifest(projectURL: projectURL)
        try validate(manifest)

        let appsDir = repoRoot.appendingPathComponent("apps", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)

        // 环境检查：ready 里的文件不齐才跑 setup；alwaysRunSetup=true 时每次构建都运行 setup
        let readyPaths = manifest.ready ?? []
        let missingBefore = readyPaths.filter {
            !fm.fileExists(atPath: projectURL.appendingPathComponent($0).path)
        }
        let shouldRunSetup = !missingBefore.isEmpty || (manifest.alwaysRunSetup == true && !(manifest.setup ?? []).isEmpty)
        if shouldRunSetup {
            guard let setupScripts = manifest.setup, !setupScripts.isEmpty else {
                throw BuildError(
                    LF(
                        "error.missingEnvironment",
                        "缺少运行环境：%1$@，且 app.json 没有配置 setup",
                        missingBefore.joined(separator: ", ")
                    )
                )
            }
            status(L("status.preparingEnvironment", "准备环境…"))
            for script in setupScripts {
                let scriptURL = projectURL.appendingPathComponent(script)
                guard fm.fileExists(atPath: scriptURL.path) else {
                    throw BuildError(LF("error.setupScriptNotFound", "setup 脚本不存在：%1$@", script))
                }
                log(LF("log.runningSetup", "==> 运行 %1$@\n", script))
                let result = try ProcessRunner.run(
                    executable: "/bin/bash",
                    arguments: [scriptURL.path],
                    cwd: projectURL,
                    log: log
                )
                guard result.status == 0 else {
                    throw BuildError(
                        LF("error.setupScriptFailed", "%1$@ 执行失败（退出码 %2$d）", script, result.status)
                    )
                }
            }
            let missingAfter = readyPaths.filter {
                !fm.fileExists(atPath: projectURL.appendingPathComponent($0).path)
            }
            if !missingAfter.isEmpty {
                throw BuildError(
                    LF("error.setupIncomplete", "setup 完成后仍缺少：%1$@", missingAfter.joined(separator: ", "))
                )
            }
        }

        let appName = manifest.appName
        let executable = manifest.executable ?? manifest.appName
        status(LF("status.generatingApp", "生成 %1$@.app…", appName))

        let stagingURL = appsDir.appendingPathComponent(".\(appName).app.building-\(UUID().uuidString.prefix(8))")
        let finalURL = appsDir.appendingPathComponent("\(appName).app")
        defer {
            if fm.fileExists(atPath: stagingURL.path) {
                try? fm.removeItem(at: stagingURL)
            }
        }

        let contentsURL = stagingURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        for resource in manifest.resources ?? [] {
            let sourceURL = projectURL.appendingPathComponent(resource)
            guard fm.fileExists(atPath: sourceURL.path) else {
                throw BuildError(LF("error.resourceNotFound", "resources 路径不存在：%1$@", resource))
            }
            var isDir: ObjCBool = false
            fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir)
            let items: [URL]
            if isDir.boolValue {
                items = try fm.contentsOfDirectory(at: sourceURL, includingPropertiesForKeys: nil)
            } else {
                items = [sourceURL]
            }
            for item in items {
                let dest = resourcesURL.appendingPathComponent(item.lastPathComponent)
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: item, to: dest)
            }
        }

        var info: [String: Any] = [:]
        for (key, value) in manifest.infoPlist ?? [:] {
            info[key] = value.anyValue
        }
        // 关键字段最后写入，避免被 app.json 覆盖
        info["CFBundleName"] = appName
        info["CFBundleDisplayName"] = appName
        info["CFBundleIdentifier"] = manifest.bundleId
        info["CFBundleExecutable"] = executable
        info["CFBundlePackageType"] = "APPL"
        info["CFBundleShortVersionString"] = manifest.version ?? "0.1.0"
        info["CFBundleVersion"] = manifest.buildVersion ?? "1"
        info["LSMinimumSystemVersion"] = manifest.minSystemVersion ?? "12.0"
        info["NSHighResolutionCapable"] = true

        let plistData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))
        try Data("APPL????".utf8).write(to: contentsURL.appendingPathComponent("PkgInfo"))

        let executableURL = macOSURL.appendingPathComponent(executable)
        if manifest.bundleExecutable == true {
            let first = manifest.entry[0]
            let entryPath = first.hasPrefix("/") ? first : projectURL.path + "/" + first
            guard fm.isExecutableFile(atPath: entryPath) else {
                throw BuildError(LF(
                    "error.bundleExecutableNotFound",
                    "找不到可执行文件：%1$@",
                    entryPath
                ))
            }
            try fm.copyItem(at: URL(fileURLWithPath: entryPath), to: executableURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        } else {
            let launcher = makeLauncher(manifest: manifest, projectURL: projectURL)
            try Data(launcher.utf8).write(to: executableURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        }

        // 源码指纹构建戳（必须在签名前写入，让签名覆盖它）
        let buildInfo = BuildInfo(
            sourceFingerprint: computeSourceFingerprint(projectURL: projectURL),
            projectPath: projectURL.path,
            appName: appName,
            bundleId: manifest.bundleId,
            builtAt: ISO8601DateFormatter().string(from: Date())
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let buildInfoData = try encoder.encode(buildInfo)
        try buildInfoData.write(to: resourcesURL.appendingPathComponent("build-info.json"))

        status(LF("status.signingApp", "签名 %1$@.app…", appName))
        let signIdentity: String
        if manifest.bundleExecutable == true, let localIdentity = resolveSignIdentity() {
            signIdentity = localIdentity
        } else {
            signIdentity = "-"
        }
        let signResult = try ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--force", "--sign", signIdentity, "--identifier", manifest.bundleId, stagingURL.path],
            cwd: nil,
            log: log
        )
        guard signResult.status == 0 else {
            throw BuildError(
                LF(
                    "error.codesignFailed",
                    "codesign 失败：%1$@",
                    signResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
        }
        let verifyResult = try ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagingURL.path],
            cwd: nil,
            log: log
        )
        guard verifyResult.status == 0 else {
            throw BuildError(
                LF(
                    "error.verifyFailed",
                    "签名校验失败：%1$@",
                    verifyResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            )
        }

        terminateRunningApp(bundleId: manifest.bundleId, log: log)

        status(L("status.writingApps", "写入 apps/…"))
        if fm.fileExists(atPath: finalURL.path) {
            let backupURL = appsDir.appendingPathComponent(".\(appName).app.old-\(UUID().uuidString.prefix(8))")
            try fm.moveItem(at: finalURL, to: backupURL)
            do {
                try fm.moveItem(at: stagingURL, to: finalURL)
                try? fm.removeItem(at: backupURL)
            } catch {
                try? fm.moveItem(at: backupURL, to: finalURL)
                throw error
            }
        } else {
            try fm.moveItem(at: stagingURL, to: finalURL)
        }

        log(LF("log.generated", "已生成 %1$@\n", finalURL.path))
        status(L("status.done", "完成"))
        return finalURL
    }
}

// MARK: - 项目文件夹扫描与版本比较

struct ProjectItem {
    enum BuildReason {
        case notBuilt
        case needsRebuild
        case sourceNewer

        var text: String {
            switch self {
            case .notBuilt:
                return L("status.notBuilt", "尚未构建")
            case .needsRebuild:
                return L("status.needsRebuild", "需要重新构建")
            case .sourceNewer:
                return L("status.sourceNewer", "代码比 App 新")
            }
        }
    }

    enum State {
        /// message 为具体原因；missing 表示纯粹是目录里没有 app.json（而非格式有误）
        case noManifest(message: String, missing: Bool)
        /// 根目录下没有 app.json、但有 Package.swift 的共享 Swift 库
        case sharedLibrary
        case needsBuild(BuildReason)
        case upToDate
    }

    let folderName: String
    let folderURL: URL
    let manifest: AppManifest?
    let appURL: URL?
    let state: State

    var isInstallable: Bool {
        switch state {
        case .noManifest, .sharedLibrary: return false
        case .needsBuild, .upToDate: return true
        }
    }

    var statusText: String {
        switch state {
        case .noManifest(_, let missing):
            return missing
                ? L("status.noManifest", "未配置 app.json")
                : L("status.invalidManifest", "app.json 有误")
        case .sharedLibrary:
            return L("status.sharedLibrary", "共享库")
        case .needsBuild(let reason):
            return reason.text
        case .upToDate:
            return L("status.upToDate", "App 已是最新")
        }
    }

    var detailStatusText: String {
        switch state {
        case .noManifest(let message, _):
            return message
        case .sharedLibrary:
            return L("status.sharedLibraryDetail", "共享 Swift 库，由其他应用通过本地 Swift Package 引用，不需要单独构建。")
        case .needsBuild(let reason):
            return reason.text
        case .upToDate:
            return L("status.upToDateDetail", "代码与 App 一致，可以直接打开")
        }
    }
}

func scanProjects(repoRoot: URL) -> [ProjectItem] {
    let fm = FileManager.default
    guard let items = try? fm.contentsOfDirectory(
        at: repoRoot,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    ) else {
        return []
    }
    let folders = items.filter { url in
        let name = url.lastPathComponent
        if name == "apps" || name == "app-installer" || url.pathExtension == "app" { return false }
        var isDirectory: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }.sorted {
        $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending
    }
    return folders.map { makeProjectItem(folderURL: $0, repoRoot: repoRoot) }
}

private func makeProjectItem(folderURL: URL, repoRoot: URL) -> ProjectItem {
    let folderName = folderURL.lastPathComponent
    let folder = folderURL.standardizedFileURL
    let fm = FileManager.default
    do {
        let manifest = try AppBuilder.readManifest(projectURL: folder)
        try AppBuilder.validate(manifest)
        let appURL = repoRoot
            .appendingPathComponent("apps", isDirectory: true)
            .appendingPathComponent("\(manifest.appName).app")
        guard fm.fileExists(atPath: appURL.path) else {
            return ProjectItem(
                folderName: folderName,
                folderURL: folder,
                manifest: manifest,
                appURL: appURL,
                state: .needsBuild(.notBuilt)
            )
        }
        let buildInfoURL = appURL.appendingPathComponent("Contents/Resources/build-info.json")
        guard let data = try? Data(contentsOf: buildInfoURL),
              let buildInfo = try? JSONDecoder().decode(BuildInfo.self, from: data) else {
            return ProjectItem(
                folderName: folderName,
                folderURL: folder,
                manifest: manifest,
                appURL: appURL,
                state: .needsBuild(.needsRebuild)
            )
        }
        let currentFingerprint = computeSourceFingerprint(projectURL: folder)
        if buildInfo.sourceFingerprint != currentFingerprint
            || buildInfo.projectPath != folder.path
            || buildInfo.appName != manifest.appName
            || buildInfo.bundleId != manifest.bundleId {
            return ProjectItem(
                folderName: folderName,
                folderURL: folder,
                manifest: manifest,
                appURL: appURL,
                state: .needsBuild(.sourceNewer)
            )
        }
        return ProjectItem(
            folderName: folderName,
            folderURL: folder,
            manifest: manifest,
            appURL: appURL,
            state: .upToDate
        )
    } catch {
        let missingManifest = (error as? BuildError)?.kind == .missingManifest
        if missingManifest,
           fm.fileExists(atPath: folder.appendingPathComponent("Package.swift").path) {
            return ProjectItem(
                folderName: folderName,
                folderURL: folder,
                manifest: nil,
                appURL: nil,
                state: .sharedLibrary
            )
        }
        return ProjectItem(
            folderName: folderName,
            folderURL: folder,
            manifest: nil,
            appURL: nil,
            state: .noManifest(message: error.localizedDescription, missing: missingManifest)
        )
    }
}

func detectRepoRoot() -> URL {
    var executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    executableURL = executableURL.resolvingSymlinksInPath()
    // <root>/AppInstaller.app/Contents/MacOS/AppInstaller -> <root>
    let fromExecutable = executableURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    let marker = fromExecutable.appendingPathComponent("app-installer").path
    if FileManager.default.fileExists(atPath: marker) {
        return fromExecutable
    }
    let fromBundle = Bundle.main.bundleURL.deletingLastPathComponent()
    if FileManager.default.fileExists(atPath: fromBundle.appendingPathComponent("app-installer").path) {
        return fromBundle
    }
    return fromExecutable
}

// MARK: - 命令行模式

func printUsage() {
    let text = [
        L("cli.usage.header", "用法："),
        L("cli.usage.gui", "  AppInstaller                               打开图形界面"),
        L("cli.usage.build", "  AppInstaller --build <项目目录> [--install]  检查环境、构建并安装到 apps/（--install 为兼容保留，可省略）"),
        L("cli.usage.list", "  AppInstaller --list                        列出根目录项目文件夹及构建状态"),
        L("cli.usage.help", "  AppInstaller --help                        显示帮助")
    ].joined(separator: "\n")
    print(text)
}

func runCLIIfNeeded() -> Bool {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.contains("--help") || args.contains("-h") {
        printUsage()
        exit(0)
    }
    if let index = args.firstIndex(of: "--build") {
        guard index + 1 < args.count else {
            fputs(L("cli.error.buildNeedsPath", "错误：--build 需要一个项目目录\n"), stderr)
            exit(2)
        }
        let rawPath = args[index + 1]
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let projectURL = URL(fileURLWithPath: rawPath, relativeTo: cwd).standardizedFileURL
        let repoRoot = detectRepoRoot()
        do {
            let installed = try AppBuilder.install(
                projectURL: projectURL,
                repoRoot: repoRoot,
                log: { chunk in
                    FileHandle.standardOutput.write(Data(chunk.utf8))
                },
                status: { text in
                    FileHandle.standardOutput.write(Data("==> \(text)\n".utf8))
                }
            )
            FileHandle.standardOutput.write(Data(LF("cli.installDone", "完成：%1$@\n", installed.path).utf8))
            exit(0)
        } catch {
            fputs(LF("cli.error.line", "错误：%1$@\n", error.localizedDescription), stderr)
            exit(1)
        }
    }
    if args.contains("--list") {
        let projects = scanProjects(repoRoot: detectRepoRoot())
        if projects.isEmpty {
            print(L("cli.noProjects", "根目录没有项目文件夹"))
        } else {
            for project in projects {
                let appName = project.manifest?.appName ?? "-"
                print("\(project.folderName)\t\(project.statusText)\t\(appName)")
            }
        }
        exit(0)
    }
    return false
}

// MARK: - 图形界面

final class ProjectCellView: NSTableCellView {
    let iconView = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown

        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .systemFont(ofSize: 13)
        nameLabel.lineBreakMode = .byTruncatingTail

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            nameLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            statusLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: nameLabel.trailingAnchor),
            statusLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 1)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

final class AppMenuRowView: NSView {
    enum Mode {
        case normal
        case needsUpdate
        case building
    }

    var onClick: (() -> Void)?
    var isEnabled = true {
        didSet {
            if !isEnabled {
                hovered = false
            }
            needsDisplay = true
        }
    }

    private(set) var mode: Mode = .normal
    private var titleText = ""
    private var progress: CGFloat = 0
    private var hovered = false
    private var trackingArea: NSTrackingArea?
    private var animationTimer: Timer?
    private var animationPhase: CGFloat = 0

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 24))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        animationTimer?.invalidate()
    }

    override var isFlipped: Bool {
        true
    }

    override var acceptsFirstResponder: Bool {
        true
    }

    func configure(title: String, mode: Mode, enabled: Bool) {
        self.titleText = title
        self.mode = mode
        self.progress = 0
        stopAnimating()
        isEnabled = enabled
        needsDisplay = true
    }

    func setBuilding(stage: String, progress: CGFloat, appName: String) {
        titleText = LF("menu.buildingTitle", "%1$@ · %2$@", appName, stage)
        mode = .building
        self.progress = min(max(progress, 0), 1)
        isEnabled = false
        startAnimatingIfNeeded()
        needsDisplay = true
    }

    func stopAnimating() {
        animationTimer?.invalidate()
        animationTimer = nil
    }

    private func startAnimatingIfNeeded() {
        guard animationTimer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.animationPhase += 0.07
            if self.animationPhase > 1 {
                self.animationPhase -= 1
            }
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        // 菜单项由本视图自己处理点击，避免 NSMenu 自动关闭。
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let trackRect = bounds.insetBy(dx: 5, dy: 2)
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: 4, yRadius: 4)

        if hovered && isEnabled {
            NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
            trackPath.fill()
        }

        if mode == .building {
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            trackPath.fill()

            NSGraphicsContext.saveGraphicsState()
            trackPath.addClip()
            let fillWidth = max(trackRect.height, trackRect.width * progress)
            let fillRect = NSRect(
                x: trackRect.minX,
                y: trackRect.minY,
                width: min(fillWidth, trackRect.width),
                height: trackRect.height
            )
            NSColor.controlAccentColor.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: 4, yRadius: 4).fill()

            let bandWidth = max(64, trackRect.width * 0.35)
            let bandX = trackRect.minX - bandWidth + (trackRect.width + bandWidth) * animationPhase
            if let gradient = NSGradient(colors: [
                NSColor.controlAccentColor.withAlphaComponent(0.0),
                NSColor.controlAccentColor.withAlphaComponent(0.42),
                NSColor.controlAccentColor.withAlphaComponent(0.0)
            ]) {
                gradient.draw(
                    in: NSRect(x: bandX, y: trackRect.minY, width: bandWidth, height: trackRect.height),
                    angle: 0
                )
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let textColor: NSColor = (isEnabled || mode == .building) ? .labelColor : .disabledControlTextColor
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.menuFont(ofSize: 0),
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]
        let textRect = NSRect(x: 14, y: 3, width: bounds.width - 28, height: bounds.height - 6)
        (titleText as NSString).draw(
            with: textRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var window: NSWindow!
    private let tableView = NSTableView()
    private let logView = NSTextView()
    private let detailTitleLabel = NSTextField(labelWithString: L("gui.selectFolderTitle", "选择左侧文件夹"))
    private let detailMetaLabel = NSTextField(labelWithString: "")
    private let detailPathLabel = NSTextField(labelWithString: "")
    private let detailStatusLabel = NSTextField(labelWithString: "")
    private let primaryButton = NSButton()
    private let refreshButton = NSButton()

    private let repoRoot = detectRepoRoot()
    private var projects: [ProjectItem] = []
    private var isBusy = false
    private var statusItem: NSStatusItem?
    private var activeStatusMenu: NSMenu?
    private var statusMenuRowViews: [String: AppMenuRowView] = [:]
    private var buildingFolderName: String?
    private var buildingAppName: String?
    private var buildingStage = ""
    private var buildingProgress: CGFloat = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenu()
        setupStatusItem()
        setupWindow()
        NSApp.activate(ignoringOtherApps: true)
        reloadProjects()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        setStatusItemIcon(
            symbolName: "shippingbox",
            description: L("statusItem.tooltip", "MacProjects 应用安装器")
        )
        if let button = item.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func setStatusItemIcon(symbolName: String, description: String) {
        guard let button = statusItem?.button else { return }
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        let image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: description
        )?.withSymbolConfiguration(configuration)
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = description
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showStatusMenu()
        } else {
            toggleMainWindow()
        }
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        statusMenuRowViews.removeAll()

        let scanned = scanProjects(repoRoot: repoRoot)
        let installable = scanned.filter { $0.isInstallable }
        if installable.isEmpty {
            let emptyItem = NSMenuItem(
                title: L("menu.noApps", "没有可打开的应用"),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            let rowWidth = statusMenuRowWidth(for: installable)
            for project in installable {
                let appName = project.manifest?.appName ?? project.folderName
                let row = AppMenuRowView(width: rowWidth)
                let isThisBuilding = isBusy && buildingFolderName == project.folderName
                if isThisBuilding {
                    row.setBuilding(
                        stage: buildingStage,
                        progress: buildingProgress,
                        appName: appName
                    )
                } else {
                    switch project.state {
                    case .upToDate:
                        row.configure(title: appName, mode: .normal, enabled: !isBusy)
                    case .needsBuild:
                        row.configure(
                            title: LF("menu.needsUpdateTitle", "%1$@ · 需更新", appName),
                            mode: .needsUpdate,
                            enabled: !isBusy
                        )
                    case .noManifest, .sharedLibrary:
                        continue
                    }
                }
                row.onClick = { [weak self, weak menu] in
                    self?.statusMenuRowClicked(project: project, menu: menu)
                }
                let item = NSMenuItem()
                item.view = row
                item.title = appName
                statusMenuRowViews[project.folderName] = row
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: L("menu.quit", "退出应用安装器"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: ""
        )
        quitItem.target = NSApp
        menu.addItem(quitItem)
        activeStatusMenu = menu
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
        activeStatusMenu = nil
        for row in statusMenuRowViews.values {
            row.stopAnimating()
        }
        statusMenuRowViews.removeAll()
    }

    private func statusMenuRowWidth(for projects: [ProjectItem]) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 0)]
        func textWidth(_ text: String) -> CGFloat {
            ceil((text as NSString).size(withAttributes: attributes).width)
        }
        func buildingWidth(appName: String) -> CGFloat {
            let stages = [
                L("gui.buildStarting", "开始构建…"),
                L("status.preparingEnvironment", "准备环境…"),
                LF("status.generatingApp", "生成 %1$@.app…", appName),
                LF("status.signingApp", "签名 %1$@.app…", appName),
                L("status.writingApps", "写入 apps/…"),
                L("status.done", "完成")
            ]
            return stages.map {
                textWidth(LF("menu.buildingTitle", "%1$@ · %2$@", appName, $0))
            }.max() ?? 0
        }

        var maxWidth: CGFloat = 0
        for project in projects {
            let appName = project.manifest?.appName ?? project.folderName
            let isThisBuilding = isBusy && buildingFolderName == project.folderName
            if isThisBuilding {
                maxWidth = max(maxWidth, buildingWidth(appName: appName))
                continue
            }
            switch project.state {
            case .noManifest, .sharedLibrary:
                continue
            case .upToDate:
                maxWidth = max(maxWidth, textWidth(appName))
            case .needsBuild:
                maxWidth = max(
                    maxWidth,
                    textWidth(LF("menu.needsUpdateTitle", "%1$@ · 需更新", appName))
                )
                maxWidth = max(maxWidth, buildingWidth(appName: appName))
            }
        }
        return max(120, maxWidth + 28)
    }

    private func statusMenuRowClicked(project: ProjectItem, menu: NSMenu?) {
        guard !isBusy else { return }
        switch project.state {
        case .noManifest, .sharedLibrary:
            return
        case .upToDate:
            if let appURL = project.appURL {
                menu?.cancelTracking()
                NSWorkspace.shared.open(appURL)
            }
        case .needsBuild:
            startBuild(for: project, openAfterBuild: true)
        }
    }

    private func updateBuildingUI(stage: String) {
        guard let appName = buildingAppName else { return }
        buildingStage = stage
        buildingProgress = max(buildingProgress, progressForStage(stage, appName: appName))
        detailStatusLabel.stringValue = stage
        detailStatusLabel.textColor = .secondaryLabelColor
        let tooltip = LF("statusItem.buildingStage", "构建 %1$@：%2$@", appName, stage)
        setStatusItemIcon(symbolName: "arrow.triangle.2.circlepath", description: tooltip)
        for (folderName, row) in statusMenuRowViews {
            if folderName == buildingFolderName {
                row.setBuilding(stage: stage, progress: buildingProgress, appName: appName)
            } else {
                row.isEnabled = false
            }
        }
    }

    private func progressForStage(_ stage: String, appName: String) -> CGFloat {
        if stage == L("gui.buildStarting", "开始构建…") { return 0.05 }
        if stage == L("status.preparingEnvironment", "准备环境…") { return 0.15 }
        if stage == LF("status.generatingApp", "生成 %1$@.app…", appName) { return 0.45 }
        if stage == LF("status.signingApp", "签名 %1$@.app…", appName) { return 0.80 }
        if stage == L("status.writingApps", "写入 apps/…") { return 0.90 }
        if stage == L("status.done", "完成") { return 1.0 }
        return buildingProgress
    }

    private func resetStatusItemAppearance() {
        guard let item = statusItem, let button = item.button else { return }
        item.length = NSStatusItem.squareLength
        button.title = ""
        button.imagePosition = .imageOnly
        setStatusItemIcon(
            symbolName: "shippingbox",
            description: L("statusItem.tooltip", "MacProjects 应用安装器")
        )
    }

    private func closeStatusMenuIfOpen(completion: @escaping () -> Void) {
        if activeStatusMenu != nil {
            activeStatusMenu?.cancelTracking()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: completion)
        } else {
            completion()
        }
    }

    private func showMainWindow() {
        guard let window = window else { return }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func toggleMainWindow() {
        guard let window = window else { return }
        if window.isVisible {
            window.orderOut(nil)
        } else {
            showMainWindow()
        }
    }

    private func setupMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: L("menu.about", "关于应用安装器"),
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: L("menu.quit", "退出应用安装器"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    private func configureButton(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
    }

    private func setupWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("window.title", "MacProjects 应用安装器")
        window.minSize = NSSize(width: 700, height: 500)
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        guard let content = window.contentView else { return }

        let leftPane = NSView()
        let rightPane = NSView()
        leftPane.translatesAutoresizingMaskIntoConstraints = false
        rightPane.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(leftPane)
        content.addSubview(rightPane)

        NSLayoutConstraint.activate([
            leftPane.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            leftPane.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            leftPane.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            leftPane.widthAnchor.constraint(equalToConstant: 230),
            rightPane.leadingAnchor.constraint(equalTo: leftPane.trailingAnchor, constant: 16),
            rightPane.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            rightPane.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            rightPane.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])

        // 左侧：项目文件夹列表
        let leftStack = NSStackView()
        leftStack.orientation = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 8
        leftStack.distribution = .fill
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftPane.addSubview(leftStack)
        NSLayoutConstraint.activate([
            leftStack.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            leftStack.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            leftStack.topAnchor.constraint(equalTo: leftPane.topAnchor),
            leftStack.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor)
        ])

        let listHeading = NSTextField(labelWithString: L("list.heading", "项目文件夹"))
        listHeading.font = .boldSystemFont(ofSize: 13)
        leftStack.addArrangedSubview(listHeading)

        let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
        tableColumn.title = L("table.folderColumn", "文件夹")
        tableColumn.resizingMask = .autoresizingMask
        tableView.addTableColumn(tableColumn)
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked(_:))

        let tableScroll = NSScrollView()
        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        tableScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        leftStack.addArrangedSubview(tableScroll)
        tableScroll.widthAnchor.constraint(equalTo: leftStack.widthAnchor).isActive = true

        configureButton(refreshButton, title: L("button.refresh", "刷新列表"), action: #selector(refreshProjects(_:)))
        leftStack.addArrangedSubview(refreshButton)

        // 右侧：选中项目详情 + 主按钮 + 日志
        let rightStack = NSStackView()
        rightStack.orientation = .vertical
        rightStack.alignment = .leading
        rightStack.spacing = 10
        rightStack.distribution = .fill
        rightStack.translatesAutoresizingMaskIntoConstraints = false
        rightPane.addSubview(rightStack)
        NSLayoutConstraint.activate([
            rightStack.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            rightStack.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor),
            rightStack.topAnchor.constraint(equalTo: rightPane.topAnchor),
            rightStack.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor)
        ])

        detailTitleLabel.font = .boldSystemFont(ofSize: 20)
        detailTitleLabel.lineBreakMode = .byTruncatingTail
        detailTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        rightStack.addArrangedSubview(detailTitleLabel)
        detailTitleLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor).isActive = true

        detailMetaLabel.font = .systemFont(ofSize: 12)
        detailMetaLabel.textColor = .secondaryLabelColor
        detailMetaLabel.lineBreakMode = .byTruncatingMiddle
        detailMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        rightStack.addArrangedSubview(detailMetaLabel)
        detailMetaLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor).isActive = true

        detailPathLabel.font = .systemFont(ofSize: 11)
        detailPathLabel.textColor = .tertiaryLabelColor
        detailPathLabel.lineBreakMode = .byTruncatingMiddle
        detailPathLabel.isSelectable = true
        detailPathLabel.translatesAutoresizingMaskIntoConstraints = false
        rightStack.addArrangedSubview(detailPathLabel)
        detailPathLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor).isActive = true

        detailStatusLabel.font = .systemFont(ofSize: 14)
        detailStatusLabel.textColor = .secondaryLabelColor
        detailStatusLabel.lineBreakMode = .byWordWrapping
        detailStatusLabel.maximumNumberOfLines = 2
        detailStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        rightStack.addArrangedSubview(detailStatusLabel)
        detailStatusLabel.widthAnchor.constraint(equalTo: rightStack.widthAnchor).isActive = true

        configureButton(primaryButton, title: L("button.buildAndInstall", "构建并安装"), action: #selector(primaryAction(_:)))
        primaryButton.controlSize = .large
        primaryButton.font = .systemFont(ofSize: 14, weight: .medium)
        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        rightStack.addArrangedSubview(primaryButton)
        NSLayoutConstraint.activate([
            primaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
            primaryButton.heightAnchor.constraint(equalToConstant: 34)
        ])

        let logHeading = NSTextField(labelWithString: L("gui.buildLogHeading", "构建日志"))
        logHeading.font = .systemFont(ofSize: 12, weight: .semibold)
        logHeading.textColor = .secondaryLabelColor
        rightStack.addArrangedSubview(logHeading)

        logView.isEditable = false
        logView.isSelectable = true
        logView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.textContainerInset = NSSize(width: 6, height: 6)
        logView.isVerticallyResizable = true
        logView.isHorizontallyResizable = false
        logView.autoresizingMask = [.width]
        logView.textContainer?.widthTracksTextView = true

        let logScroll = NSScrollView()
        logScroll.documentView = logView
        logScroll.hasVerticalScroller = true
        logScroll.borderType = .bezelBorder
        logScroll.translatesAutoresizingMaskIntoConstraints = false
        logScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        logScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        rightStack.addArrangedSubview(logScroll)
        logScroll.widthAnchor.constraint(equalTo: rightStack.widthAnchor).isActive = true

        window.makeKeyAndOrderFront(nil)
        updateDetail()
    }

    private func selectedProject() -> ProjectItem? {
        let row = tableView.selectedRow
        guard row >= 0, row < projects.count else { return nil }
        return projects[row]
    }

    private func reloadProjects(selectingFolderName: String? = nil) {
        let targetName = selectingFolderName ?? selectedProject()?.folderName
        projects = scanProjects(repoRoot: repoRoot)
        tableView.reloadData()
        var targetIndex: Int?
        if let targetName = targetName,
           let index = projects.firstIndex(where: { $0.folderName == targetName }) {
            targetIndex = index
        } else if let index = projects.firstIndex(where: { $0.isInstallable }) {
            targetIndex = index
        } else if !projects.isEmpty {
            targetIndex = 0
        }
        if let index = targetIndex {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        } else {
            tableView.deselectAll(nil)
        }
        updateDetail()
    }

    private func updateDetail() {
        refreshButton.isEnabled = !isBusy
        tableView.isEnabled = !isBusy
        guard let project = selectedProject() else {
            detailTitleLabel.stringValue = L("gui.selectFolderTitle", "选择左侧文件夹")
            detailMetaLabel.stringValue = ""
            detailPathLabel.stringValue = ""
            detailStatusLabel.stringValue = L("gui.noSelectionHint", "根目录下的项目文件夹会列在左侧")
            detailStatusLabel.textColor = .secondaryLabelColor
            primaryButton.isHidden = true
            primaryButton.isEnabled = false
            return
        }
        detailTitleLabel.stringValue = project.folderName
        if let manifest = project.manifest {
            detailMetaLabel.stringValue = "\(manifest.appName)  ·  \(manifest.bundleId)"
        } else if case .sharedLibrary = project.state {
            detailMetaLabel.stringValue = "Swift Package"
        } else {
            detailMetaLabel.stringValue = L("status.noManifest", "未配置 app.json")
        }
        detailPathLabel.stringValue = project.folderURL.path
        detailStatusLabel.stringValue = project.detailStatusText
        switch project.state {
        case .noManifest(_, let missing):
            primaryButton.isHidden = true
            primaryButton.isEnabled = false
            detailStatusLabel.textColor = missing ? .secondaryLabelColor : .systemRed
        case .sharedLibrary:
            primaryButton.isHidden = true
            primaryButton.isEnabled = false
            detailStatusLabel.textColor = .secondaryLabelColor
        case .needsBuild:
            primaryButton.isHidden = false
            primaryButton.title = L("button.buildAndInstall", "构建并安装")
            primaryButton.isEnabled = !isBusy
            detailStatusLabel.textColor = .systemOrange
        case .upToDate:
            primaryButton.isHidden = false
            primaryButton.title = L("button.open", "打开")
            primaryButton.isEnabled = !isBusy
            detailStatusLabel.textColor = .systemGreen
        }
    }

    private func appendLog(_ text: String) {
        logView.string += text
        logView.scrollToEndOfDocument(nil)
    }

    @objc private func refreshProjects(_ sender: Any?) {
        guard !isBusy else { return }
        reloadProjects()
    }

    @objc private func primaryAction(_ sender: Any?) {
        guard let project = selectedProject(), !isBusy else { return }
        switch project.state {
        case .noManifest, .sharedLibrary:
            return
        case .upToDate:
            if let appURL = project.appURL {
                NSWorkspace.shared.open(appURL)
            }
        case .needsBuild:
            startBuild(for: project, openAfterBuild: false)
        }
    }

    @objc private func tableDoubleClicked(_ sender: Any?) {
        guard let project = selectedProject(), !isBusy else { return }
        if case .upToDate = project.state, let appURL = project.appURL {
            NSWorkspace.shared.open(appURL)
        }
    }

    private func startBuild(for project: ProjectItem, openAfterBuild: Bool) {
        guard !isBusy else { return }
        isBusy = true
        logView.string = ""
        let root = repoRoot
        let folderName = project.folderName
        let projectURL = project.folderURL
        buildingFolderName = folderName
        buildingAppName = project.manifest?.appName ?? project.folderName
        buildingStage = L("gui.buildStarting", "开始构建…")
        buildingProgress = 0
        updateDetail()
        updateBuildingUI(stage: buildingStage)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let installedURL = try AppBuilder.install(
                    projectURL: projectURL,
                    repoRoot: root,
                    log: { chunk in
                        DispatchQueue.main.async {
                            self?.appendLog(chunk)
                        }
                    },
                    status: { text in
                        DispatchQueue.main.async {
                            self?.updateBuildingUI(stage: text)
                        }
                    }
                )
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isBusy = false
                    self.buildingFolderName = nil
                    self.buildingAppName = nil
                    self.buildingStage = ""
                    self.buildingProgress = 0
                    self.resetStatusItemAppearance()
                    self.reloadProjects(selectingFolderName: folderName)
                    self.closeStatusMenuIfOpen {
                        if openAfterBuild {
                            NSWorkspace.shared.open(installedURL)
                        }
                    }
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isBusy = false
                    self.buildingFolderName = nil
                    self.buildingAppName = nil
                    self.buildingStage = ""
                    self.buildingProgress = 0
                    self.resetStatusItemAppearance()
                    self.appendLog(LF("log.errorLine", "\n错误：%1$@\n", message))
                    self.reloadProjects(selectingFolderName: folderName)
                    self.detailStatusLabel.stringValue = LF("gui.buildFailedStatus", "构建失败：%1$@", message)
                    self.detailStatusLabel.textColor = .systemRed
                    self.closeStatusMenuIfOpen {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = L("alert.buildFailedTitle", "构建或安装失败")
                        alert.informativeText = message
                        alert.addButton(withTitle: L("alert.ok", "好"))
                        NSApp.activate(ignoringOtherApps: true)
                        alert.runModal()
                    }
                }
            }
        }
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        projects.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < projects.count else { return nil }
        let project = projects[row]
        let identifier = NSUserInterfaceItemIdentifier("ProjectCell")
        let cell: ProjectCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? ProjectCellView {
            cell = reused
        } else {
            let newCell = ProjectCellView()
            newCell.identifier = identifier
            cell = newCell
        }
        cell.nameLabel.stringValue = project.folderName
        cell.statusLabel.stringValue = project.statusText
        switch project.state {
        case .noManifest, .sharedLibrary:
            cell.statusLabel.textColor = .secondaryLabelColor
        case .needsBuild:
            cell.statusLabel.textColor = .systemOrange
        case .upToDate:
            cell.statusLabel.textColor = .systemGreen
        }
        let icon = NSWorkspace.shared.icon(forFile: project.folderURL.path)
        icon.size = NSSize(width: 24, height: 24)
        cell.iconView.image = icon
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateDetail()
    }
}

// MARK: - 入口

if !runCLIIfNeeded() {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
