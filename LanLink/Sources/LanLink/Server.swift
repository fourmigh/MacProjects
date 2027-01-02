import Foundation
import Network

/// 局域网通道服务端：监听 TCP 端口并通过 Bonjour 广播；
/// 处理配对（数字比对）和已配对设备的加密路由请求。
public final class LanLinkServer: @unchecked Sendable {
    public static let defaultPort: UInt16 = 51888
    public static let maxPortAttempts = 20

    private let store: LanLinkStore
    private let serviceType: String
    private let queue = DispatchQueue(label: "org.caojun.lanlink.server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var handlers: [String: (LinkRequest) throws -> Data] = [:]
    private var notifiers: [String: (LinkRequest) -> Void] = [:]
    private var connections: [ObjectIdentifier: FrameConnection] = [:]
    private var pending: [String: PendingPairing] = [:]
    private var currentPort: UInt16 = 0

    /// 是否允许新设备发起配对（默认允许）。
    public var pairingEnabled = true

    /// 状态与配对回调都在主线程。
    public weak var delegate: LanLinkServerDelegate?

    public init(store: LanLinkStore, serviceType: String) {
        self.store = store
        self.serviceType = serviceType
    }

    public var port: UInt16 {
        lock.lock()
        defer { lock.unlock() }
        return currentPort
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return listener != nil
    }

    public var pendingPairings: [PendingPairing] {
        lock.lock()
        defer { lock.unlock() }
        return Array(pending.values)
    }

    /// 注册业务路由：负载对通道模块是不透明字节，由宿主处理。
    public func register(route: String, handler: @escaping (LinkRequest) throws -> Data) {
        lock.lock()
        handlers[route] = handler
        lock.unlock()
    }

    /// 注册单向通知路由：持久会话里客户端连续发 NOTIFY 帧，服务端只回调，不返回响应；
    /// 回调异常不会断开连接。
    public func registerNotify(route: String, handler: @escaping (LinkRequest) -> Void) {
        lock.lock()
        notifiers[route] = handler
        lock.unlock()
    }

    // MARK: 启动 / 停止

    /// 从 preferredPort 开始尝试，端口被占用时顺延；返回实际监听端口。
    @discardableResult
    public func start(preferredPort: UInt16 = LanLinkServer.defaultPort) async throws -> UInt16 {
        stop()
        var lastError: Error = LanLinkError.internalError("无法启动服务")
        for offset in 0..<Self.maxPortAttempts {
            let portInt = Int(preferredPort) + offset
            guard portInt > 0, portInt <= 65535, let nwPort = NWEndpoint.Port(rawValue: UInt16(portInt)) else { break }
            do {
                let newListener = try await makeListener(port: nwPort)
                lock.lock()
                listener = newListener
                currentPort = UInt16(portInt)
                lock.unlock()
                let startedPort = UInt16(portInt)
                DispatchQueue.main.async { [weak self] in
                    self?.delegate?.serverDidStart(port: startedPort)
                }
                return startedPort
            } catch {
                lastError = error
                if !Self.isAddressInUse(error) { break }
            }
        }
        throw lastError
    }

    public func stop() {
        lock.lock()
        let current = listener
        let hadListener = current != nil
        listener = nil
        currentPort = 0
        let pendings = Array(pending.values)
        pending.removeAll()
        let openConnections = Array(connections.values)
        connections.removeAll()
        lock.unlock()
        current?.cancel()
        for conn in openConnections { conn.close() }
        for item in pendings { item.reject() }
        if hadListener {
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.serverDidStop(error: nil)
            }
        }
    }

    private static func isAddressInUse(_ error: Error) -> Bool {
        if case let NWError.posix(code) = error, code == .EADDRINUSE { return true }
        return false
    }

    private func makeListener(port: NWEndpoint.Port) async throws -> NWListener {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let newListener = try NWListener(using: params, on: port)
        let identity = store.identity
        newListener.service = NWListener.Service(
            name: identity.deviceName,
            type: serviceType,
            domain: nil,
            txtRecord: Self.txtRecord(deviceId: identity.deviceId)
        )
        newListener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            let frame = FrameConnection(connection: connection)
            Task { await self.handleConnection(frame) }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            newListener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume()
                case .failed(let error):
                    resumed = true
                    newListener.cancel()
                    continuation.resume(throwing: error)
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: LanLinkError.connectionClosed("服务已取消"))
                default:
                    break
                }
            }
            newListener.start(queue: queue)
        }
        return newListener
    }

    /// DNS-SD TXT 报文：若干个「1 字节长度 + key=value」。
    static func txtRecord(deviceId: String) -> Data {
        var data = Data()
        for entry in ["v=1", "id=\(deviceId)"] {
            let bytes = Data(entry.utf8)
            guard bytes.count <= 255 else { continue }
            data.append(UInt8(bytes.count))
            data.append(bytes)
        }
        return data
    }

    // MARK: 连接处理

    private func handleConnection(_ conn: FrameConnection) async {
        let connId = ObjectIdentifier(conn)
        lock.lock()
        connections[connId] = conn
        lock.unlock()
        defer {
            lock.lock()
            connections.removeValue(forKey: connId)
            lock.unlock()
            conn.close()
        }
        var errorAllowed = true
        do {
            conn.armTimeout(10)
            try await conn.start()
            let helloFrame = try await conn.receiveFrame()
            let hello = try Wire.parseHello(helloFrame)
            let identity = store.identity

            if hello.intent != Wire.intentSession && hello.intent != Wire.intentPair {
                throw LanLinkError.badRequest("未知的连接意图")
            }
            if hello.intent == Wire.intentSession {
                guard store.isTrusted(deviceId: hello.deviceId, publicKey: hello.staticPub) else {
                    throw LanLinkError.notPaired
                }
            } else {
                lock.lock()
                let enabled = pairingEnabled
                lock.unlock()
                guard enabled else { throw LanLinkError.pairingClosed }
            }

            let ephemeral = LinkCrypto.generateKeyPair()
            let ackFrame = try Wire.helloAckPayload(identity: identity, ephemeralPub: ephemeral.publicKeyData)
            try await conn.sendFrame(ackFrame)
            let keys = try Handshake.derive(
                role: .responder,
                hello: helloFrame,
                helloAck: ackFrame,
                staticKey: identity.keyPair.privateKey,
                peerStaticPub: hello.staticPub,
                ephemeralKey: ephemeral.privateKey,
                peerEphemeralPub: hello.ephemeralPub
            )

            // 客户端认证：证明它持有 HELLO 里长期公钥对应的私钥
            let authFrame = try await conn.receiveFrame()
            let clientMac = try Wire.parseMac(authFrame, expectedType: Wire.typeClientAuth)
            guard LinkCrypto.constantTimeEquals(clientMac, Handshake.clientAuth(keys)) else {
                throw LanLinkError.authFailed
            }
            try await conn.sendFrame(Wire.macPayload(Wire.typeServerAuth, Handshake.serverAuth(keys)))
            errorAllowed = false
            conn.disarmTimeout()

            if hello.intent == Wire.intentPair {
                await handlePairing(conn, hello: hello, keys: keys)
            } else {
                await handleSession(conn, hello: hello, keys: keys)
            }
        } catch {
            let mapped = conn.mapError(error)
            if errorAllowed && !conn.isClosed {
                conn.armTimeout(1)
                try? await conn.sendFrame(Wire.errorPayload(code: mapped.code, message: mapped.errorDescription ?? ""))
            }
        }
    }

    private func handler(for route: String) -> ((LinkRequest) throws -> Data)? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[route]
    }

    private func notifier(for route: String) -> ((LinkRequest) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        return notifiers[route]
    }

    private func handleSession(_ conn: FrameConnection, hello: Wire.Hello, keys: HandshakeKeys) async {
        do {
            let channel = EncryptedChannel(connection: conn, keys: keys, isInitiator: false)
            // 首帧沿用 20 秒超时；收到首帧后解除，持久会话可长时间空闲等待后续动作
            conn.armTimeout(20)
            var firstFrame = true
            while true {
                let requestFrame = try await channel.receive()
                if firstFrame {
                    firstFrame = false
                    conn.disarmTimeout()
                }
                if requestFrame.first == Wire.typeNotify {
                    let parsed = try Wire.parseNotify(requestFrame)
                    guard let notifier = notifier(for: parsed.route) else { continue }
                    let request = LinkRequest(
                        peerDeviceId: hello.deviceId,
                        peerDeviceName: hello.deviceName,
                        route: parsed.route,
                        payload: parsed.payload
                    )
                    notifier(request)
                    continue
                }
                let parsed = try Wire.parseRequest(requestFrame)
                let response: Data
                if let handler = handler(for: parsed.route) {
                    let request = LinkRequest(
                        peerDeviceId: hello.deviceId,
                        peerDeviceName: hello.deviceName,
                        route: parsed.route,
                        payload: parsed.payload
                    )
                    do {
                        let result = try handler(request)
                        response = Wire.responsePayload(status: 0, payload: result)
                    } catch {
                        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        response = Wire.responsePayload(status: 1, payload: Data(message.utf8))
                    }
                } else {
                    response = Wire.responsePayload(
                        status: 1,
                        payload: Data("没有注册路由：\(parsed.route)".utf8)
                    )
                }
                try await channel.send(response)
            }
        } catch {
            // 加密通道建立后的错误直接关闭连接，客户端会返回连接已断开
        }
    }

    private func addPending(_ item: PendingPairing) {
        lock.lock()
        pending[item.id] = item
        lock.unlock()
    }

    private func removePending(_ id: String) {
        lock.lock()
        pending.removeValue(forKey: id)
        lock.unlock()
    }

    private func handlePairing(_ conn: FrameConnection, hello: Wire.Hello, keys: HandshakeKeys) async {
        let gate = PairingGate()
        let pendingId = UUID().uuidString
        let pendingItem = PendingPairing(
            id: pendingId,
            deviceId: hello.deviceId,
            deviceName: hello.deviceName,
            host: conn.remoteAddress,
            port: 0,
            sas: keys.sas,
            onResolved: { [weak self] in self?.removePending(pendingId) },
            approve: { gate.resolve(.localApprove) },
            reject: { gate.resolve(.localReject) }
        )
        addPending(pendingItem)
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.serverDidReceivePairingRequest(pendingItem)
        }

        let acceptMac = Handshake.acceptMac(keys)
        conn.armTimeout(120)
        // 只启动一个读任务，避免和后续读取并发；结果同时交给闸门
        let readTask = Task { () -> GateOutcome in
            let result: GateOutcome
            do {
                let frame = try await conn.receiveFrame()
                if frame.count == 33, frame[frame.startIndex] == Wire.typePairAccept {
                    let mac = Data(frame.dropFirst())
                    result = LinkCrypto.constantTimeEquals(mac, acceptMac) ? .remoteAccept : .remoteReject("校验失败")
                } else if frame.count >= 2, frame[frame.startIndex] == Wire.typePairReject {
                    var offset = 2
                    let message = (try? Wire.readString(frame, offset: &offset)) ?? ""
                    result = .remoteReject(message)
                } else if frame.first == Wire.typeError {
                    let parsed = try Wire.parseError(frame)
                    result = .remoteReject(parsed.message)
                } else {
                    result = .remoteReject("未知消息")
                }
            } catch {
                result = conn.timedOut ? .timeout : .closed
            }
            gate.resolve(result)
            return result
        }

        func finish() {
            removePending(pendingId)
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.serverDidFinishPairing(pendingItem)
            }
        }

        let outcome = await gate.wait()
        switch outcome {
        case .remoteAccept:
            let trusted = store.addTrusted(deviceId: hello.deviceId, deviceName: hello.deviceName, publicKey: hello.staticPub)
            conn.armTimeout(5)
            try? await conn.sendFrame(Wire.macPayload(Wire.typePairAccept, acceptMac))
            finish()
            DispatchQueue.main.async { [weak self] in self?.delegate?.serverDidPair(trusted) }
        case .localApprove:
            let trusted = store.addTrusted(deviceId: hello.deviceId, deviceName: hello.deviceName, publicKey: hello.staticPub)
            conn.armTimeout(5)
            try? await conn.sendFrame(Wire.macPayload(Wire.typePairAccept, acceptMac))
            conn.armTimeout(10)
            let follow = await readTask.value
            if case .remoteReject(let reason) = follow {
                // 客户端在最后一刻拒绝了：回滚服务端信任
                store.removeTrusted(deviceId: hello.deviceId)
                finish()
                _ = reason
                return
            }
            finish()
            DispatchQueue.main.async { [weak self] in self?.delegate?.serverDidPair(trusted) }
        case .remoteReject(let reason):
            conn.armTimeout(2)
            try? await conn.sendFrame(Wire.pairRejectPayload(code: LanLinkError.rejected(reason).code, message: reason))
            readTask.cancel()
            finish()
        case .localReject:
            conn.armTimeout(2)
            try? await conn.sendFrame(Wire.pairRejectPayload(code: LanLinkError.rejected("").code, message: ""))
            readTask.cancel()
            finish()
        case .timeout, .closed:
            readTask.cancel()
            finish()
        }
    }
}
