import Foundation
import Network

/// 极简本地 HTTP 服务：把 HLS/直接媒体缓存喂给 AVPlayer。
/// 支持「边下边播」：分片还没下载完时等待下载线程写完再返回；支持 GET / HEAD / Range。
/// 只监听 127.0.0.1。
public final class LocalMediaServer {
    public static let shared = LocalMediaServer()

    private static let manifestTimeout: TimeInterval = 60
    private static let fileTimeout: TimeInterval = 90

    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "org.caojun.player.LocalMediaServer.listener")
    private let connectionQueue = DispatchQueue(
        label: "org.caojun.player.LocalMediaServer.connections",
        attributes: .concurrent
    )
    private let lock = NSLock()
    private var _port: UInt16?
    private let rootDirectory: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("WebFilm/downloads", isDirectory: true)
        self.rootDirectory = base
        start()
    }

    public var port: UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return _port
    }

    /// 等待服务就绪（最多 2 秒），返回端口。
    public func ensureStarted() -> UInt16? {
        if let port { return port }
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if let port { return port }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return port
    }

    private func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: params)
            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state {
                    self?.lock.lock()
                    self?._port = listener.port?.rawValue
                    self?.lock.unlock()
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: listenerQueue)
            self.listener = listener
        } catch {
            // 本地服务启动失败时由播放器显示错误。
        }
    }

    public func playbackURL(downloadId: String) -> URL? {
        guard let port = ensureStarted() else { return nil }
        let dir = rootDirectory.appendingPathComponent(downloadId, isDirectory: true)
        if let manifest = readManifest(dir), manifest.directFile != nil {
            return URL(string: "http://127.0.0.1:\(port)/direct/\(downloadId)")
        }
        return URL(string: "http://127.0.0.1:\(port)/play/\(downloadId)/index.m3u8")
    }

    // MARK: - 连接处理

    private func handle(_ connection: NWConnection) {
        connection.start(queue: connectionQueue)
        receiveRequest(connection, buffer: Data())
    }

    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var combined = buffer
            if let data, !data.isEmpty {
                combined.append(data)
            }
            let terminator = Data("\r\n\r\n".utf8)
            if let range = combined.range(of: terminator) {
                let headerData = combined.subdata(in: 0..<range.lowerBound)
                let raw = String(data: headerData, encoding: .utf8) ?? ""
                self.connectionQueue.async {
                    self.route(rawRequest: raw, connection: connection)
                }
                return
            }
            if error != nil || isComplete || combined.count > 64 * 1024 {
                connection.cancel()
                return
            }
            self.receiveRequest(connection, buffer: combined)
        }
    }

    private func route(rawRequest: String, connection: NWConnection) {
        let lines = rawRequest.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            respond(connection, status: "400 Bad Request", contentType: "text/plain", body: Data(), method: "GET")
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            respond(connection, status: "400 Bad Request", contentType: "text/plain", body: Data(), method: "GET")
            return
        }
        let method = String(parts[0]).uppercased()
        guard method == "GET" || method == "HEAD" else {
            respond(connection, status: "405 Method Not Allowed", contentType: "text/plain", body: Data(), method: method)
            return
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let path = String(parts[1].split(separator: "?").first ?? "")
        route(path: path, headers: headers, method: method, connection: connection)
    }

    private func route(path: String, headers: [String: String], method: String, connection: NWConnection) {
        let comps = path.split(separator: "/").map(String.init)
        guard comps.count >= 2 else {
            respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
            return
        }
        let kind = comps[0]
        let id = comps[1]
        let dir = rootDirectory.appendingPathComponent(id, isDirectory: true)
        let base = "http://127.0.0.1:\(port ?? 0)"

        switch kind {
        case "play":
            guard let manifest = waitForManifest(dir: dir, timeout: Self.manifestTimeout) else {
                respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
                return
            }
            if manifest.directFile != nil {
                respondRedirect(connection, location: "\(base)/direct/\(id)", method: method)
                return
            }
            let playlist = buildLocalPlaylist(manifest: manifest, id: id, port: port ?? 0)
            respond(
                connection,
                status: "200 OK",
                contentType: "application/vnd.apple.mpegurl",
                body: Data(playlist.utf8),
                method: method,
                extraHeaders: ["Cache-Control": "no-cache"]
            )
        case "direct":
            guard let manifest = waitForManifest(dir: dir, timeout: Self.manifestTimeout),
                  let file = manifest.directFile,
                  let data = waitForFile(
                      dir.appendingPathComponent(file),
                      dir: dir,
                      timeout: Self.manifestTimeout
                  ) else {
                respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
                return
            }
            respond(
                connection,
                status: "200 OK",
                contentType: "video/mp4",
                body: data,
                method: method,
                headers: headers,
                extraHeaders: ["Accept-Ranges": "bytes"]
            )
        case "seg":
            guard comps.count >= 3, let index = Int(comps[2]) else {
                respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
                return
            }
            serveFile(
                dir.appendingPathComponent("seg_\(index).ts"),
                dir: dir,
                contentType: "video/mp2t",
                headers: headers,
                method: method,
                connection: connection
            )
        case "key":
            guard comps.count >= 3, let index = Int(comps[2]) else {
                respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
                return
            }
            serveFile(
                dir.appendingPathComponent("key_\(index).key"),
                dir: dir,
                contentType: "application/octet-stream",
                headers: headers,
                method: method,
                connection: connection
            )
        case "init":
            guard comps.count >= 3, let index = Int(comps[2]) else {
                respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
                return
            }
            serveFile(
                dir.appendingPathComponent("init_\(index).mp4"),
                dir: dir,
                contentType: "video/mp4",
                headers: headers,
                method: method,
                connection: connection
            )
        default:
            respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
        }
    }

    private func serveFile(
        _ url: URL,
        dir: URL,
        contentType: String,
        headers: [String: String],
        method: String,
        connection: NWConnection
    ) {
        guard let data = waitForFile(url, dir: dir, timeout: Self.fileTimeout) else {
            respond(connection, status: "404 Not Found", contentType: "text/plain", body: Data(), method: method)
            return
        }
        respond(
            connection,
            status: "200 OK",
            contentType: contentType,
            body: data,
            method: method,
            headers: headers,
            extraHeaders: ["Accept-Ranges": "bytes"]
        )
    }

    // MARK: - 文件等待与清单

    private func readManifest(_ dir: URL) -> DownloadManifest? {
        let url = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(DownloadManifest.self, from: data)
    }

    private func readState(_ dir: URL) -> String? {
        let url = dir.appendingPathComponent("state.txt")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func waitForManifest(dir: URL, timeout: TimeInterval) -> DownloadManifest? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let manifest = readManifest(dir) { return manifest }
            if !FileManager.default.fileExists(atPath: dir.path) { return nil }
            let state = readState(dir)
            if state == "failed" || state == "cancelled" { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return readManifest(dir)
    }

    private func waitForFile(_ url: URL, dir: URL, timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return data
            }
            if !FileManager.default.fileExists(atPath: dir.path) { return nil }
            let state = readState(dir)
            if state == "failed" || state == "cancelled" { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if let data = try? Data(contentsOf: url), !data.isEmpty { return data }
        return nil
    }

    private func buildLocalPlaylist(manifest: DownloadManifest, id: String, port: UInt16) -> String {
        let base = "http://127.0.0.1:\(port)"
        var lines: [String] = []
        var segIndex = -1
        var initIndex = -1
        var keyIndex = -1
        for raw in manifest.playlist.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("#EXT-X-KEY") {
                keyIndex += 1
                var replaced = trimmed
                if let range = replaced.range(of: "URI=\"[^\"]*\"", options: .regularExpression) {
                    replaced.replaceSubrange(range, with: "URI=\"\(base)/key/\(id)/\(keyIndex)\"")
                }
                lines.append(replaced)
            } else if trimmed.hasPrefix("#EXT-X-MAP") {
                initIndex += 1
                var replaced = trimmed
                if let range = replaced.range(of: "URI=\"[^\"]*\"", options: .regularExpression) {
                    replaced.replaceSubrange(range, with: "URI=\"\(base)/init/\(id)/\(initIndex)\"")
                }
                lines.append(replaced)
            } else if trimmed.hasPrefix("#") || trimmed.isEmpty {
                lines.append(line)
            } else {
                segIndex += 1
                lines.append("\(base)/seg/\(id)/\(segIndex)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - HTTP 响应

    private func respond(
        _ connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        method: String,
        headers: [String: String] = [:],
        extraHeaders: [String: String] = [:]
    ) {
        var statusLine = status
        var payload = body
        var responseHeaders: [String: String] = [:]
        for (key, value) in extraHeaders { responseHeaders[key] = value }
        responseHeaders["Content-Type"] = contentType
        responseHeaders["Access-Control-Allow-Origin"] = "*"
        responseHeaders["Cache-Control"] = responseHeaders["Cache-Control"] ?? "no-cache"
        responseHeaders["Accept-Ranges"] = responseHeaders["Accept-Ranges"] ?? "bytes"

        let total = body.count
        if let rangeHeader = headers["range"], rangeHeader.hasPrefix("bytes="), total > 0 {
            let spec = rangeHeader.dropFirst("bytes=".count)
            let firstSpec = spec.split(separator: ",").first.map(String.init) ?? ""
            let parts = firstSpec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            var start = 0
            var end = total - 1
            var valid = false
            if parts.count == 2 {
                if parts[0].isEmpty, let suffix = Int(parts[1]) {
                    start = max(0, total - suffix)
                    end = total - 1
                    valid = suffix > 0
                } else if let s = Int(parts[0]) {
                    start = s
                    if let e = Int(parts[1]), !parts[1].isEmpty {
                        end = min(e, total - 1)
                    }
                    valid = start >= 0 && start < total && start <= end
                }
            }
            if valid {
                payload = body.subdata(in: start..<(end + 1))
                statusLine = "206 Partial Content"
                responseHeaders["Content-Range"] = "bytes \(start)-\(end)/\(total)"
            } else {
                respondRaw(
                    connection,
                    status: "416 Range Not Satisfiable",
                    body: Data(),
                    headers: ["Content-Range": "bytes */\(total)", "Content-Type": "text/plain"],
                    method: method
                )
                return
            }
        }
        responseHeaders["Content-Length"] = "\(payload.count)"
        respondRaw(connection, status: statusLine, body: payload, headers: responseHeaders, method: method)
    }

    private func respondRedirect(_ connection: NWConnection, location: String, method: String) {
        respondRaw(
            connection,
            status: "302 Found",
            body: Data(),
            headers: ["Location": location, "Content-Length": "0"],
            method: method
        )
    }

    private func respondRaw(
        _ connection: NWConnection,
        status: String,
        body: Data,
        headers: [String: String],
        method: String
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            header += "\(key): \(value)\r\n"
        }
        header += "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        if method != "HEAD" {
            payload.append(body)
        }
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

/// 单个下载任务的清单，保存在任务目录下的 manifest.json。
public struct DownloadManifest: Codable, Sendable {
    public var playlist: String
    public var segmentCount: Int
    public var keyCount: Int
    public var initCount: Int
    /// 直接媒体文件（mp4 等）时非空，值为任务目录内的文件名。
    public var directFile: String? = nil

    public init(
        playlist: String,
        segmentCount: Int,
        keyCount: Int,
        initCount: Int,
        directFile: String? = nil
    ) {
        self.playlist = playlist
        self.segmentCount = segmentCount
        self.keyCount = keyCount
        self.initCount = initCount
        self.directFile = directFile
    }
}
