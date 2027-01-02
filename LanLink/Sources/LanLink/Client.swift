import Foundation
import CryptoKit

/// 局域网通道客户端：对已配对设备发起加密路由请求，或发起数字比对配对。
public final class LanLinkClient: @unchecked Sendable {
    private let store: LanLinkStore

    public init(store: LanLinkStore) {
        self.store = store
    }

    /// 同步发送一个业务请求并等待响应。route 与 payload 对通道模块不透明。
    public func request(
        host: String,
        port: UInt16,
        route: String,
        payload: Data,
        timeout: TimeInterval = 20
    ) async throws -> Data {
        guard !route.isEmpty, route.utf8.count <= Wire.maxStringBytes else {
            throw LanLinkError.badRequest("路由名不正确")
        }
        let conn = try await FrameConnection.connect(host: host, port: port, timeout: 10)
        defer { conn.close() }
        do {
            let channel = try await openChannel(connection: conn)
            conn.armTimeout(timeout)
            try await channel.send(try Wire.requestPayload(route: route, payload: payload))
            let responseFrame = try await channel.receive()
            let response = try Wire.parseResponse(responseFrame)
            conn.disarmTimeout()
            if response.status == 0 { return response.payload }
            throw LanLinkError.handlerError(String(data: response.payload, encoding: .utf8) ?? "对方处理失败")
        } catch {
            throw conn.mapError(error)
        }
    }

    /// 建立持久加密会话：握手完成后连接保持打开，可连续调用 `LanLinkSession.send` 发送单向 NOTIFY 帧，
    /// 直到本端 `close()` 或对端断开。`onClosed` 在主线程回调，仅对意外断开/对端关闭触发。
    public func openSession(
        host: String,
        port: UInt16,
        timeout: TimeInterval = 20,
        onClosed: (@Sendable (LanLinkError?) -> Void)? = nil
    ) async throws -> LanLinkSession {
        let conn = try await FrameConnection.connect(host: host, port: port, timeout: 10)
        do {
            let channel = try await openChannel(connection: conn)
            let session = LanLinkSession(connection: conn, channel: channel, onClosed: onClosed)
            session.startReader()
            return session
        } catch {
            conn.close()
            throw conn.mapError(error)
        }
    }

    private func openChannel(connection conn: FrameConnection) async throws -> EncryptedChannel {
        let identity = store.identity
        conn.armTimeout(10)
        let ephemeral = LinkCrypto.generateKeyPair()
        let helloFrame = try Wire.helloPayload(
            intent: Wire.intentSession,
            identity: identity,
            ephemeralPub: ephemeral.publicKeyData
        )
        try await conn.sendFrame(helloFrame)
        let reply = try await receiveOrThrow(conn)
        let ack = try Wire.parseHelloAck(reply)
        let keys = try Handshake.derive(
            role: .initiator,
            hello: helloFrame,
            helloAck: reply,
            staticKey: identity.keyPair.privateKey,
            peerStaticPub: ack.staticPub,
            ephemeralKey: ephemeral.privateKey,
            peerEphemeralPub: ack.ephemeralPub
        )
        try await conn.sendFrame(Wire.macPayload(Wire.typeClientAuth, Handshake.clientAuth(keys)))
        let serverAuth = try await receiveOrThrow(conn)
        let mac = try Wire.parseMac(serverAuth, expectedType: Wire.typeServerAuth)
        guard LinkCrypto.constantTimeEquals(mac, Handshake.serverAuth(keys)) else {
            throw LanLinkError.authFailed
        }
        // 对方的长期公钥必须和本机保存的已配对记录一致
        guard store.isTrusted(deviceId: ack.deviceId, publicKey: ack.staticPub) else {
            throw LanLinkError.notPaired
        }
        conn.disarmTimeout()
        return EncryptedChannel(connection: conn, keys: keys, isInitiator: true)
    }

    /// 发起配对。返回会话对象，收到 SAS 后由界面调用 `approve()` / `reject()`。
    @discardableResult
    public func startPairing(
        host: String,
        port: UInt16,
        peerName: String = "",
        timeout: TimeInterval = 120,
        delegate: LanLinkPairingDelegate
    ) -> PairingSession {
        let gate = PairingGate()
        let session = PairingSession(
            peerName: peerName,
            peerHost: host,
            peerPort: port,
            gate: gate,
            onResolved: {}
        )
        Task { [weak self] in
            guard let self else { return }
            await self.runPairing(
                host: host,
                port: port,
                peerName: peerName,
                gate: gate,
                timeout: timeout,
                delegate: delegate,
                session: session
            )
        }
        return session
    }

    private func runPairing(
        host: String,
        port: UInt16,
        peerName: String,
        gate: PairingGate,
        timeout: TimeInterval,
        delegate: LanLinkPairingDelegate,
        session: PairingSession
    ) async {
        func notify(_ block: @escaping () -> Void) {
            DispatchQueue.main.async(execute: block)
        }
        var opened: FrameConnection?
        do {
            let conn = try await FrameConnection.connect(host: host, port: port, timeout: 10)
            opened = conn
            defer { conn.close() }
            let identity = store.identity
            conn.armTimeout(10)
            let ephemeral = LinkCrypto.generateKeyPair()
            let helloFrame = try Wire.helloPayload(
                intent: Wire.intentPair,
                identity: identity,
                ephemeralPub: ephemeral.publicKeyData
            )
            try await conn.sendFrame(helloFrame)
            let reply = try await receiveOrThrow(conn)
            let ack = try Wire.parseHelloAck(reply)
            let keys = try Handshake.derive(
                role: .initiator,
                hello: helloFrame,
                helloAck: reply,
                staticKey: identity.keyPair.privateKey,
                peerStaticPub: ack.staticPub,
                ephemeralKey: ephemeral.privateKey,
                peerEphemeralPub: ack.ephemeralPub
            )
            try await conn.sendFrame(Wire.macPayload(Wire.typeClientAuth, Handshake.clientAuth(keys)))
            let serverAuth = try await receiveOrThrow(conn)
            let mac = try Wire.parseMac(serverAuth, expectedType: Wire.typeServerAuth)
            guard LinkCrypto.constantTimeEquals(mac, Handshake.serverAuth(keys)) else {
                throw LanLinkError.authFailed
            }
            conn.disarmTimeout()

            let acceptMac = Handshake.acceptMac(keys)
            conn.armTimeout(timeout)
            // 读任务只读一次，结果同时交给闸门
            let readTask = Task { () -> GateOutcome in
                let result: GateOutcome
                do {
                    let frame = try await conn.receiveFrame()
                    if frame.count == 33, frame[frame.startIndex] == Wire.typePairAccept {
                        let received = Data(frame.dropFirst())
                        result = LinkCrypto.constantTimeEquals(received, acceptMac) ? .remoteAccept : .remoteReject("握手校验失败")
                    } else if frame.count >= 2, frame[frame.startIndex] == Wire.typePairReject {
                        var offset = 2
                        let message = (try? Wire.readString(frame, offset: &offset)) ?? ""
                        result = .remoteReject(message)
                    } else if frame.first == Wire.typeError {
                        let parsed = try Wire.parseError(frame)
                        result = .remoteReject(parsed.message)
                    } else {
                        result = .remoteReject("未知响应")
                    }
                } catch {
                    result = conn.timedOut ? .timeout : .closed
                }
                gate.resolve(result)
                return result
            }
            // 握手完成后两端显示同一组 SAS，由用户比对
            notify { delegate.pairing(session, didReceiveSas: keys.sas) }

            func saveServer() -> TrustedDevice {
                store.addTrusted(
                    deviceId: ack.deviceId,
                    deviceName: ack.deviceName.isEmpty ? peerName : ack.deviceName,
                    publicKey: ack.staticPub
                )
            }

            let outcome = await gate.wait()
            switch outcome {
            case .remoteAccept:
                let trusted = saveServer()
                conn.armTimeout(2)
                try? await conn.sendFrame(Wire.macPayload(Wire.typePairAccept, acceptMac))
                notify { delegate.pairing(session, didPair: trusted) }
            case .localApprove:
                conn.armTimeout(2)
                try? await conn.sendFrame(Wire.macPayload(Wire.typePairAccept, acceptMac))
                conn.armTimeout(10)
                let follow = await readTask.value
                switch follow {
                case .remoteAccept:
                    let trusted = saveServer()
                    notify { delegate.pairing(session, didPair: trusted) }
                case .remoteReject(let reason):
                    notify { delegate.pairing(session, didReject: reason.isEmpty ? "对方拒绝配对" : reason) }
                case .timeout:
                    notify { delegate.pairing(session, didFail: .timeout("等待对方确认超时")) }
                default:
                    notify { delegate.pairing(session, didFail: .connectionClosed("对方已断开")) }
                }
            case .localReject:
                conn.armTimeout(2)
                try? await conn.sendFrame(Wire.pairRejectPayload(code: LanLinkError.rejected("").code, message: ""))
                readTask.cancel()
                notify { delegate.pairing(session, didReject: "已取消") }
            case .remoteReject(let reason):
                readTask.cancel()
                notify { delegate.pairing(session, didReject: reason.isEmpty ? "对方拒绝配对" : reason) }
            case .timeout:
                readTask.cancel()
                notify { delegate.pairing(session, didFail: .timeout("配对超时")) }
            case .closed:
                readTask.cancel()
                notify { delegate.pairing(session, didFail: .connectionClosed("对方已断开")) }
            }
        } catch {
            let mapped: LanLinkError
            if let opened { mapped = opened.mapError(error) } else if let link = error as? LanLinkError {
                mapped = link
            } else {
                mapped = .internalError(error.localizedDescription)
            }
            notify { delegate.pairing(session, didFail: mapped) }
        }
    }

    /// 读一帧；如果是对端发来的明文 ERROR 帧，直接抛出对应错误。
    private func receiveOrThrow(_ conn: FrameConnection) async throws -> Data {
        let frame = try await conn.receiveFrame()
        if frame.first == Wire.typeError {
            let parsed = try Wire.parseError(frame)
            throw LanLinkError.fromCode(parsed.code, message: parsed.message)
        }
        return frame
    }
}

/// 持久加密会话：握手一次后复用同一条 AES-256-GCM 通道连续发送单向 NOTIFY 帧。
/// 本端 `close()` 幂等且不触发 `onClosed`；对端断开或写完失败会触发一次 `onClosed`（主线程）。
public final class LanLinkSession: @unchecked Sendable {
    private let connection: FrameConnection
    private let channel: EncryptedChannel
    private let onClosed: (@Sendable (LanLinkError?) -> Void)?
    private let lock = NSLock()
    private var closedFlag = false
    private var readerTask: Task<Void, Never>?

    init(
        connection: FrameConnection,
        channel: EncryptedChannel,
        onClosed: (@Sendable (LanLinkError?) -> Void)?
    ) {
        self.connection = connection
        self.channel = channel
        self.onClosed = onClosed
    }

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closedFlag
    }

    func startReader() {
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                // 单向会话里服务端不主动发业务帧；阻塞读用于及时发现对端关闭
                while true {
                    _ = try await self.channel.receive()
                }
            } catch {
                self.finish(self.connection.mapError(error))
            }
        }
        lock.lock()
        readerTask = task
        lock.unlock()
    }

    /// 在持久会话里发送一条单向通知帧，对端不会返回响应。
    public func send(route: String, payload: Data) async throws {
        guard !route.isEmpty, route.utf8.count <= Wire.maxStringBytes else {
            throw LanLinkError.badRequest("路由名不正确")
        }
        let frame = try Wire.notifyPayload(route: route, payload: payload)
        if isClosed {
            throw LanLinkError.connectionClosed("连接已断开")
        }
        do {
            try await channel.send(frame)
        } catch {
            let mapped = connection.mapError(error)
            finish(mapped)
            throw mapped
        }
    }

    public func close() {
        finish(nil)
    }

    private func finish(_ error: LanLinkError?) {
        lock.lock()
        if closedFlag {
            lock.unlock()
            return
        }
        closedFlag = true
        let task = readerTask
        readerTask = nil
        lock.unlock()
        connection.close()
        task?.cancel()
        if let error {
            if let onClosed {
                DispatchQueue.main.async { onClosed(error) }
            }
        }
    }
}
