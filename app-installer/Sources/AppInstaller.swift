import Cocoa

// MARK: - app.json 模型

enum PlistValue: Codable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)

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
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "不支持的 Info.plist 值类型")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        }
    }

    var anyValue: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value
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
    let setup: [String]?
    let ready: [String]?
}

// MARK: - 错误与工具

struct BuildError: LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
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

// MARK: - 集中打包器

enum AppBuilder {
    static func readManifest(projectURL: URL) throws -> AppManifest {
        let manifestURL = projectURL.appendingPathComponent("app.json")
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw BuildError("目录里没有 app.json：\(projectURL.path)")
        }
        do {
            let data = try Data(contentsOf: manifestURL)
            return try JSONDecoder().decode(AppManifest.self, from: data)
        } catch {
            throw BuildError("app.json 解析失败：\(error.localizedDescription)")
        }
    }

    private static func validate(_ manifest: AppManifest) throws {
        func checkName(_ value: String, field: String) throws {
            guard !value.isEmpty,
                  value != ".",
                  value != "..",
                  !value.hasPrefix("."),
                  !value.contains("/"),
                  !value.contains(":") else {
                throw BuildError("app.json 的 \(field) 不合法：\(value)")
            }
        }
        try checkName(manifest.appName, field: "appName")
        let executable = manifest.executable ?? manifest.appName
        try checkName(executable, field: "executable")
        guard !manifest.bundleId.isEmpty, !manifest.bundleId.contains(where: { $0.isWhitespace }) else {
            throw BuildError("app.json 的 bundleId 不合法：\(manifest.bundleId)")
        }
        guard let firstEntry = manifest.entry.first, !firstEntry.isEmpty else {
            throw BuildError("app.json 缺少 entry")
        }
        for key in (manifest.env ?? [:]).keys {
            guard isValidEnvName(key) else {
                throw BuildError("app.json 的 env 变量名不合法：\(key)")
            }
        }
        for path in manifest.ready ?? [] {
            guard !path.isEmpty, !path.hasPrefix("/") else {
                throw BuildError("app.json 的 ready 路径必须是项目内相对路径：\(path)")
            }
        }
        for script in manifest.setup ?? [] {
            guard !script.isEmpty, !script.hasPrefix("/") else {
                throw BuildError("app.json 的 setup 路径必须是项目内相对路径：\(script)")
            }
        }
    }

    private static func makeLauncher(manifest: AppManifest, projectURL: URL) -> String {
        let rootPath = projectURL.path
        let executable = manifest.executable ?? manifest.appName

        var lines = [
            "#!/bin/sh",
            "set -e",
            "ROOT=\(shellQuote(rootPath))",
            "cd \"$ROOT\""
        ]

        for (key, rawValue) in (manifest.env ?? [:]).sorted(by: { $0.key < $1.key }) {
            let value = rawValue.replacingOccurrences(of: "{ROOT}", with: rootPath)
            lines.append("export \(key)=\(shellQuote(value))")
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

    private static func terminateRunningApp(bundleId: String, log: (String) -> Void) {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        guard !running.isEmpty else { return }
        for app in running {
            log("==> 退出正在运行的 \(app.localizedName ?? bundleId)\n")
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
            throw BuildError("项目目录不存在：\(projectURL.path)")
        }

        let manifest = try readManifest(projectURL: projectURL)
        try validate(manifest)

        let appsDir = repoRoot.appendingPathComponent("apps", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)

        // 环境检查：ready 里的文件不齐才跑 setup
        let readyPaths = manifest.ready ?? []
        let missingBefore = readyPaths.filter {
            !fm.fileExists(atPath: projectURL.appendingPathComponent($0).path)
        }
        if !missingBefore.isEmpty {
            guard let setupScripts = manifest.setup, !setupScripts.isEmpty else {
                throw BuildError("缺少运行环境：\(missingBefore.joined(separator: ", "))，且 app.json 没有配置 setup")
            }
            status("准备环境…")
            for script in setupScripts {
                let scriptURL = projectURL.appendingPathComponent(script)
                guard fm.fileExists(atPath: scriptURL.path) else {
                    throw BuildError("setup 脚本不存在：\(script)")
                }
                log("==> 运行 \(script)\n")
                let result = try ProcessRunner.run(
                    executable: "/bin/bash",
                    arguments: [scriptURL.path],
                    cwd: projectURL,
                    log: log
                )
                guard result.status == 0 else {
                    throw BuildError("\(script) 执行失败（退出码 \(result.status)）")
                }
            }
            let missingAfter = readyPaths.filter {
                !fm.fileExists(atPath: projectURL.appendingPathComponent($0).path)
            }
            if !missingAfter.isEmpty {
                throw BuildError("setup 完成后仍缺少：\(missingAfter.joined(separator: ", "))")
            }
        }

        let appName = manifest.appName
        let executable = manifest.executable ?? manifest.appName
        status("生成 \(appName).app…")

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

        let launcher = makeLauncher(manifest: manifest, projectURL: projectURL)
        let executableURL = macOSURL.appendingPathComponent(executable)
        try Data(launcher.utf8).write(to: executableURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        status("签名 \(appName).app…")
        let signResult = try ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--force", "--sign", "-", "--identifier", manifest.bundleId, stagingURL.path],
            cwd: nil,
            log: log
        )
        guard signResult.status == 0 else {
            throw BuildError("codesign 失败：\(signResult.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let verifyResult = try ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagingURL.path],
            cwd: nil,
            log: log
        )
        guard verifyResult.status == 0 else {
            throw BuildError("签名校验失败：\(verifyResult.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        terminateRunningApp(bundleId: manifest.bundleId, log: log)

        status("写入 apps/…")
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

        log("已生成 \(finalURL.path)\n")
        status("完成")
        return finalURL
    }
}

// MARK: - 已安装应用扫描

struct InstalledApp {
    let url: URL
    let name: String
    let bundleId: String
}

func scanInstalledApps(repoRoot: URL) -> [InstalledApp] {
    let appsDir = repoRoot.appendingPathComponent("apps", isDirectory: true)
    guard let items = try? FileManager.default.contentsOfDirectory(
        at: appsDir,
        includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles]
    ) else {
        return []
    }
    return items
        .filter { $0.pathExtension == "app" }
        .compactMap { url in
            let plistURL = url.appendingPathComponent("Contents/Info.plist")
            let info = NSDictionary(contentsOf: plistURL) as? [String: Any]
            let name = (info?["CFBundleDisplayName"] as? String)
                ?? (info?["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            let bundleId = (info?["CFBundleIdentifier"] as? String) ?? ""
            return InstalledApp(url: url, name: name, bundleId: bundleId)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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
    let text = """
    用法：
      AppInstaller                               打开图形界面
      AppInstaller --build <项目目录> [--install]  检查环境、构建并安装到 apps/（--install 为兼容保留，可省略）
      AppInstaller --list                        列出 apps/ 里已安装的应用
      AppInstaller --help                        显示帮助
    """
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
            fputs("错误：--build 需要一个项目目录\n", stderr)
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
            FileHandle.standardOutput.write(Data("完成：\(installed.path)\n".utf8))
            exit(0)
        } catch {
            fputs("错误：\(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
    if args.contains("--list") {
        let apps = scanInstalledApps(repoRoot: detectRepoRoot())
        if apps.isEmpty {
            print("apps/ 里还没有应用")
        } else {
            for app in apps {
                print("\(app.name)\t\(app.url.path)")
            }
        }
        exit(0)
    }
    return false
}

// MARK: - 图形界面

final class AppDelegate: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var window: NSWindow!
    private let tableView = NSTableView()
    private let logView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "就绪")
    private let projectLabel = NSTextField(labelWithString: "尚未选择项目目录")
    private let openButton = NSButton()
    private let revealButton = NSButton()
    private let refreshButton = NSButton()
    private let chooseButton = NSButton()
    private let buildButton = NSButton()

    private let repoRoot = detectRepoRoot()
    private var apps: [InstalledApp] = []
    private var projectURL: URL?
    private var isBusy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenu()
        setupWindow()
        NSApp.activate(ignoringOtherApps: true)

        if let path = UserDefaults.standard.string(forKey: "lastProject"),
           FileManager.default.fileExists(atPath: path) {
            setProject(URL(fileURLWithPath: path))
        }
        reloadApps()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func setupMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "关于应用安装器",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出应用安装器",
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
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "MacProjects 应用安装器"
        window.minSize = NSSize(width: 680, height: 520)
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window

        guard let content = window.contentView else { return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])

        // 已安装应用
        let installedHeading = NSTextField(labelWithString: "已安装应用（apps/）")
        installedHeading.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(installedHeading)

        let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        tableColumn.title = "应用"
        tableColumn.resizingMask = .autoresizingMask
        tableView.addTableColumn(tableColumn)
        tableView.headerView = nil
        tableView.rowHeight = 34
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openSelectedApp(_:))

        let tableScroll = NSScrollView()
        tableScroll.documentView = tableView
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        tableScroll.heightAnchor.constraint(equalToConstant: 170).isActive = true
        tableScroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(tableScroll)

        configureButton(openButton, title: "打开", action: #selector(openSelectedApp(_:)))
        configureButton(revealButton, title: "在 Finder 中显示", action: #selector(revealSelectedApp(_:)))
        configureButton(refreshButton, title: "刷新", action: #selector(refreshApps(_:)))
        let listButtons = NSStackView(views: [openButton, revealButton, refreshButton])
        listButtons.orientation = .horizontal
        listButtons.spacing = 8
        stack.addArrangedSubview(listButtons)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(separator)

        // 从项目目录构建
        let buildHeading = NSTextField(labelWithString: "从项目目录构建")
        buildHeading.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(buildHeading)

        projectLabel.font = .systemFont(ofSize: 12)
        projectLabel.lineBreakMode = .byTruncatingMiddle
        projectLabel.isSelectable = true
        projectLabel.translatesAutoresizingMaskIntoConstraints = false
        projectLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(projectLabel)

        configureButton(chooseButton, title: "选择目录…", action: #selector(chooseProject(_:)))
        configureButton(buildButton, title: "构建并安装", action: #selector(buildAndInstall(_:)))
        let buildButtons = NSStackView(views: [chooseButton, buildButton])
        buildButtons.orientation = .horizontal
        buildButtons.spacing = 8
        stack.addArrangedSubview(buildButtons)

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.addArrangedSubview(statusLabel)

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
        logScroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        logScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        logScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.addArrangedSubview(logScroll)

        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        updateButtons()
    }

    private func reloadApps(selecting url: URL? = nil) {
        apps = scanInstalledApps(repoRoot: repoRoot)
        tableView.reloadData()
        if let url = url,
           let index = apps.firstIndex(where: { $0.url.standardizedFileURL.path == url.standardizedFileURL.path }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        } else if !apps.isEmpty && tableView.selectedRow < 0 {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updateButtons()
    }

    private func selectedApp() -> InstalledApp? {
        let row = tableView.selectedRow
        guard row >= 0, row < apps.count else { return nil }
        return apps[row]
    }

    private func updateButtons() {
        let hasSelection = selectedApp() != nil && !isBusy
        openButton.isEnabled = hasSelection
        revealButton.isEnabled = hasSelection
        refreshButton.isEnabled = !isBusy
        chooseButton.isEnabled = !isBusy
        buildButton.isEnabled = !isBusy && projectURL != nil
    }

    private func setProject(_ url: URL) {
        projectURL = url
        UserDefaults.standard.set(url.path, forKey: "lastProject")
        do {
            let manifest = try AppBuilder.readManifest(projectURL: url)
            let relative = url.path.replacingOccurrences(of: repoRoot.path + "/", with: "")
            projectLabel.stringValue = "\(manifest.appName)  ·  \(relative)  ·  \(manifest.bundleId)"
            projectLabel.textColor = .labelColor
            statusLabel.stringValue = "就绪：点击“构建并安装”"
        } catch {
            projectLabel.stringValue = url.path
            projectLabel.textColor = .systemRed
            statusLabel.stringValue = "未检测到有效的 app.json"
        }
        updateButtons()
    }

    private func appendLog(_ text: String) {
        logView.string += text
        logView.scrollToEndOfDocument(nil)
    }

    @objc private func openSelectedApp(_ sender: Any?) {
        guard let app = selectedApp() else { return }
        NSWorkspace.shared.open(app.url)
    }

    @objc private func revealSelectedApp(_ sender: Any?) {
        guard let app = selectedApp() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([app.url])
    }

    @objc private func refreshApps(_ sender: Any?) {
        reloadApps(selecting: selectedApp()?.url)
    }

    @objc private func chooseProject(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = projectURL ?? repoRoot
        panel.message = "选择包含 app.json 的项目目录"
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            setProject(url)
        }
    }

    @objc private func buildAndInstall(_ sender: Any?) {
        guard let projectURL = projectURL, !isBusy else { return }
        isBusy = true
        updateButtons()
        logView.string = ""
        statusLabel.stringValue = "开始构建…"

        let root = repoRoot
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let installed = try AppBuilder.install(
                    projectURL: projectURL,
                    repoRoot: root,
                    log: { chunk in
                        DispatchQueue.main.async {
                            self?.appendLog(chunk)
                        }
                    },
                    status: { text in
                        DispatchQueue.main.async {
                            self?.statusLabel.stringValue = text
                        }
                    }
                )
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isBusy = false
                    self.reloadApps(selecting: installed)
                    self.statusLabel.stringValue = "已安装到 apps/：\(installed.lastPathComponent)"
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.isBusy = false
                    self.appendLog("\n错误：\(message)\n")
                    self.statusLabel.stringValue = "构建或安装失败"
                    self.updateButtons()
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "构建或安装失败"
                    alert.informativeText = message
                    alert.addButton(withTitle: "好")
                    alert.runModal()
                }
            }
        }
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        apps.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < apps.count else { return nil }
        let app = apps[row]
        let identifier = NSUserInterfaceItemIdentifier("AppCell")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            let newCell = NSTableCellView()
            newCell.identifier = identifier

            let imageView = NSImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.imageScaling = .scaleProportionallyUpOrDown

            let textField = NSTextField(labelWithString: "")
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.lineBreakMode = .byTruncatingTail

            newCell.addSubview(imageView)
            newCell.addSubview(textField)
            newCell.imageView = imageView
            newCell.textField = textField

            NSLayoutConstraint.activate([
                imageView.leadingAnchor.constraint(equalTo: newCell.leadingAnchor, constant: 8),
                imageView.centerYAnchor.constraint(equalTo: newCell.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 22),
                imageView.heightAnchor.constraint(equalToConstant: 22),
                textField.leadingAnchor.constraint(equalTo: imageView.trailingAnchor, constant: 8),
                textField.trailingAnchor.constraint(equalTo: newCell.trailingAnchor, constant: -8),
                textField.centerYAnchor.constraint(equalTo: newCell.centerYAnchor)
            ])
            cell = newCell
        }

        cell.textField?.stringValue = app.name
        let icon = NSWorkspace.shared.icon(forFile: app.url.path)
        icon.size = NSSize(width: 22, height: 22)
        cell.imageView?.image = icon
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }
}

// MARK: - 入口

if !runCLIIfNeeded() {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    application.run()
}
