import Foundation
import CryptoKit
@testable import LanLink

enum PairOutcome {
    case sas(String)
    case paired(TrustedDevice)
    case rejected(String)
    case failed(LanLinkError)
}

final class PairObserver: LanLinkPairingDelegate, @unchecked Sendable {
    var autoApprove: Bool
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PairOutcome, Never>?
    private var terminal: PairOutcome?
    private(set) var sasValue: String?

    init(autoApprove: Bool) {
        self.autoApprove = autoApprove
    }

    func wait() async -> PairOutcome {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let terminal {
                self.terminal = nil
                lock.unlock()
                continuation.resume(returning: terminal)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    private func finish(_ outcome: PairOutcome) {
        lock.lock()
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: outcome)
        } else {
            if terminal == nil { terminal = outcome }
            lock.unlock()
        }
    }

    func pairing(_ session: PairingSession, didReceiveSas sas: String) {
                lock.lock()
        sasValue = sas
        lock.unlock()
        if autoApprove {
            session.approve()
        } else {
            finish(.sas(sas))
        }
    }

    func pairing(_ session: PairingSession, didPair device: TrustedDevice) { finish(.paired(device)) }
    func pairing(_ session: PairingSession, didReject reason: String) { finish(.rejected(reason)) }
    func pairing(_ session: PairingSession, didFail error: LanLinkError) { finish(.failed(error)) }
}

final class ServerObserver: LanLinkServerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _pending: [PendingPairing] = []
    private var _paired: [TrustedDevice] = []
    var onPending: ((PendingPairing) -> Void)?

    var pending: [PendingPairing] {
        lock.lock()
        defer { lock.unlock() }
        return _pending
    }

    var paired: [TrustedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return _paired
    }

    func serverDidStart(port: UInt16) {}

    func serverDidReceivePairingRequest(_ pairing: PendingPairing) {
        lock.lock()
        _pending.append(pairing)
        lock.unlock()
        onPending?(pairing)
    }

    func serverDidPair(_ device: TrustedDevice) {
        lock.lock()
        _paired.append(device)
        lock.unlock()
    }

    func serverDidFinishPairing(_ pairing: PendingPairing) {
        lock.lock()
        _pending.removeAll { $0.id == pairing.id }
        lock.unlock()
    }
}

@main
struct LanLinkSelfTest {

    static func tempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lanlink-selftest-\(name)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func main() async {
        var failures = 0
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            checks += 1
            if !condition {
                failures += 1
                print("FAIL: \(message)")
            }
        }

        // 1. HKDF / SAS / AES-GCM 基础
        let prk = LinkCrypto.hkdfExtract(salt: Data("salt".utf8), ikm: Data("ikm".utf8))
        let okm = LinkCrypto.hkdfExpand(prk: prk, info: Data("info".utf8), length: 42)
        check(okm.count == 42, "hkdf length")
        check(
            LinkCrypto.hkdfExpand(prk: prk, info: Data("info".utf8), length: 42) == okm,
            "hkdf deterministic"
        )
        check(LinkCrypto.sas(from: Data([0, 0, 0, 0])) == "000000", "sas zero")
        check(LinkCrypto.sas(from: Data([0x00, 0x0f, 0x42, 0x40])) == "000000", "sas exact million")
        check(LinkCrypto.sas(from: Data([0x00, 0x0f, 0x42, 0x41])) == "000001", "sas million+1")
        let key = Data((0..<32).map { UInt8($0) })
        let nonce = Data(count: 12)
        let sealed = try! LinkCrypto.seal(key: key, nonce: nonce, plaintext: Data("hello".utf8))
        check(try! LinkCrypto.open(key: key, nonce: nonce, combined: sealed) == Data("hello".utf8), "aes roundtrip")
        var tampered = sealed
        tampered[tampered.startIndex] ^= 0x01
        check((try? LinkCrypto.open(key: key, nonce: nonce, combined: tampered)) == nil, "aes tamper rejected")
        var wrongNonce = nonce
        wrongNonce[11] = 1
        check((try? LinkCrypto.open(key: key, nonce: wrongNonce, combined: sealed)) == nil, "aes nonce bound")

        // 2. 中间人：两端算出的 SAS 不一致
        do {
            let cStatic = LinkCrypto.generateKeyPair()
            let cEph = LinkCrypto.generateKeyPair()
            let sStatic = LinkCrypto.generateKeyPair()
            let sEph = LinkCrypto.generateKeyPair()
            let mStatic = LinkCrypto.generateKeyPair()
            let mEph = LinkCrypto.generateKeyPair()
            let helloToServer = try! Wire.helloPayload(
                intent: Wire.intentPair,
                identity: LinkIdentity(deviceId: "client", deviceName: "手机", keyPair: cStatic),
                ephemeralPub: cEph.publicKeyData
            )
            // 客户端看到的是攻击者的 ACK
            let fakeAck = try! Wire.helloAckPayload(
                identity: LinkIdentity(deviceId: "server", deviceName: "Mac", keyPair: mStatic),
                ephemeralPub: mEph.publicKeyData
            )
            let clientKeys = try! Handshake.derive(
                role: .initiator,
                hello: helloToServer,
                helloAck: fakeAck,
                staticKey: cStatic.privateKey,
                peerStaticPub: mStatic.publicKeyData,
                ephemeralKey: cEph.privateKey,
                peerEphemeralPub: mEph.publicKeyData
            )
            // 服务端看到的是攻击者伪造的 HELLO（公钥是攻击者的）
            let fakeHello = try! Wire.helloPayload(
                intent: Wire.intentPair,
                identity: LinkIdentity(deviceId: "client", deviceName: "手机", keyPair: mStatic),
                ephemeralPub: mEph.publicKeyData
            )
            let realAck = try! Wire.helloAckPayload(
                identity: LinkIdentity(deviceId: "server", deviceName: "Mac", keyPair: sStatic),
                ephemeralPub: sEph.publicKeyData
            )
            let serverKeys = try! Handshake.derive(
                role: .responder,
                hello: fakeHello,
                helloAck: realAck,
                staticKey: sStatic.privateKey,
                peerStaticPub: mStatic.publicKeyData,
                ephemeralKey: sEph.privateKey,
                peerEphemeralPub: mEph.publicKeyData
            )
            // 直接连接（无中间人）时两端 SAS 一致
            let cleanHello = try! Wire.helloPayload(
                intent: Wire.intentSession,
                identity: LinkIdentity(deviceId: "client", deviceName: "手机", keyPair: cStatic),
                ephemeralPub: cEph.publicKeyData
            )
            let cleanAck = try! Wire.helloAckPayload(
                identity: LinkIdentity(deviceId: "server", deviceName: "Mac", keyPair: sStatic),
                ephemeralPub: sEph.publicKeyData
            )
            let a = try! Handshake.derive(
                role: .initiator, hello: cleanHello, helloAck: cleanAck,
                staticKey: cStatic.privateKey, peerStaticPub: sStatic.publicKeyData,
                ephemeralKey: cEph.privateKey, peerEphemeralPub: sEph.publicKeyData
            )
            let b = try! Handshake.derive(
                role: .responder, hello: cleanHello, helloAck: cleanAck,
                staticKey: sStatic.privateKey, peerStaticPub: cStatic.publicKeyData,
                ephemeralKey: sEph.privateKey, peerEphemeralPub: cEph.publicKeyData
            )
            check(a.sas == b.sas && a.c2sKey == b.c2sKey && a.s2cKey == b.s2cKey, "clean handshake agrees")
            check(a.sas != clientKeys.sas, "mitm client sas differs")
            check(a.sas != serverKeys.sas, "mitm server sas differs")
            check(Handshake.clientAuth(a) == Handshake.clientAuth(b), "client auth agrees")
        }

        // 2.5 跨端互操作向量：与 Android 版 LanLinkTest 使用同一组固定密钥和期望值
        do {
            func d(_ text: String) -> Data { Data(base64Encoded: text)! }
            func keyPair(_ raw: String) -> LinkCrypto.KeyPair {
                LinkCrypto.KeyPair(privateKey: try! P256.KeyAgreement.PrivateKey(rawRepresentation: d(raw)))
            }
            func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
            let cS = keyPair("7NEHyE4zPeRRz7Jo1+Of8b8BMELizudtLGpDdFc7Qvk=")
            let cSPub = d("BGnZWgo7J335QR59QSot4Gip+G/ynCrywbJV59PXEiXH1eYdg5RK4YWx4waQRGAnMLjGE1HYFwhrDWjNM56RAwo=")
            let cE = keyPair("IdLerlexchd6x/LSo/flgnQVCo9JdnhQ7LywwTeTNSw=")
            let cEPub = d("BK2uS4JmOsf5LwJF+lvdYOuBVUAGl1Yp1id+surIEHA3oVO09iRMpx7A3emgaS2ieprxKthP10aXOfmLhKpMOrM=")
            let sS = keyPair("K2Q1L20xBb/Oq4gyrinxWghMBJv0w3C/ce4lQPAuo0Y=")
            let sSPub = d("BI0bWnkcYABEr/y7xJGyAIq3pHPTrx6pykB0fQsJD8KedAzYze2vSLHiuq0cxKZ9kXaw1UIoqT0WRmmpc7G/kt0=")
            let sE = keyPair("3f1gpyD2e/gphyIoR/OiYsFt6fZ2VF2YtsuMVxUKtl4=")
            let sEPub = d("BBGSPAnhMQYfk7iK7neJa/RO2ks7AjRw8leEmnHSrBmnAMXLiQ9MHMYNXIz4wwxbnn3MnxUbPVk1FeCbUFKW1Tk=")
            check(cS.publicKeyData == cSPub, "vector cS pub")
            let hello = try! Wire.helloPayload(intent: Wire.intentPair, identity: LinkIdentity(deviceId: "client", deviceName: "手机", keyPair: cS), ephemeralPub: cEPub)
            let ack = try! Wire.helloAckPayload(identity: LinkIdentity(deviceId: "server", deviceName: "Mac", keyPair: sS), ephemeralPub: sEPub)
            let keys = try! Handshake.derive(
                role: .initiator, hello: hello, helloAck: ack,
                staticKey: cS.privateKey, peerStaticPub: sSPub,
                ephemeralKey: cE.privateKey, peerEphemeralPub: sEPub
            )
            check(keys.sas == "363329", "vector sas")
            check(hex(keys.authKey) == "32d2a7ad4f77c54405d34c1cfb9bd1b21617c8bb9e62726658eba01752a1bd5d", "vector auth")
            check(hex(keys.c2sKey) == "f6fb504cec4bfe8dec114904601c8632f3e034d4fc4e82f793f89b34902e8147", "vector c2s")
            check(hex(keys.s2cKey) == "d117186a1d5df36c8c13f4d6cbeedc6b8fce29229a329f37c1576b5257236c42", "vector s2c")
            check(hex(Handshake.clientAuth(keys)) == "c4bcdc2871fa0684edbc61809250adec4142553c2eb6bb609beef35c7e1e928d", "vector clientAuth")
            check(hex(Handshake.serverAuth(keys)) == "893e7cc22555a055c73b608dc503c3edaca5b026e66ae56b697e73a73d859189", "vector serverAuth")
            check(hex(Handshake.acceptMac(keys)) == "2a2f86046d2a171e838775ce901ad498cf10bfea7de8a88c284f48a47f8c934f", "vector accept")
            let serverKeys = try! Handshake.derive(
                role: .responder, hello: hello, helloAck: ack,
                staticKey: sS.privateKey, peerStaticPub: cSPub,
                ephemeralKey: sE.privateKey, peerEphemeralPub: cEPub
            )
            check(keys.sas == serverKeys.sas && keys.c2sKey == serverKeys.c2sKey && keys.s2cKey == serverKeys.s2cKey, "vector server agrees")
        }

        // 3. 回环：配对 + 加密路由 + 未配对被拒 + 拒绝配对 + 持久化
        let serverDir = tempDir("server")
        let clientDir = tempDir("client")
        let serverStore = LanLinkStore(directory: serverDir, defaultDeviceName: "测试 Mac")
        let clientStore = LanLinkStore(directory: clientDir, defaultDeviceName: "测试手机")
        let server = LanLinkServer(store: serverStore, serviceType: "_webfilm-sync._tcp")
        let serverObserver = ServerObserver()
        server.delegate = serverObserver
        server.register(route: "history/sync") { request in
            Data("echo:".utf8) + request.payload
        }
        let port: UInt16
        do {
            port = try await server.start(preferredPort: 52888)
            check(port >= 52888, "server port bound")
        } catch {
            print("FAIL: server start: \(error)")
            exit(1)
        }
        let client = LanLinkClient(store: clientStore)

        // 未配对直接请求 → 被拒
        do {
            _ = try await client.request(host: "127.0.0.1", port: port, route: "history/sync", payload: Data("x".utf8))
            check(false, "untrusted request should fail")
        } catch let error as LanLinkError {
            check(error == .notPaired, "untrusted request notPaired, got \(error)")
        } catch {
            check(false, "unexpected error \(error)")
        }

        // 拒绝配对
        do {
            let observer = PairObserver(autoApprove: false)
            let session = client.startPairing(host: "127.0.0.1", port: port, peerName: "测试 Mac", delegate: observer)
            let first = await observer.wait()
            guard case .sas(let sas) = first, sas.count == 6 else {
                check(false, "expected sas, got \(first)")
                return
            }
            session.reject()
            let second = await observer.wait()
            if case .rejected = second { check(true, "rejected") } else { check(false, "expected rejected, got \(second)") }
            check(clientStore.trustedDevices.isEmpty, "client not paired after reject")
            try? await Task.sleep(nanoseconds: 300_000_000)
            check(serverStore.trustedDevices.isEmpty, "server not paired after reject")
        }

        // 手机端确认配对
        var clientSas = ""
        do {
            let observer = PairObserver(autoApprove: true)
            _ = client.startPairing(host: "127.0.0.1", port: port, peerName: "测试 Mac", delegate: observer)
            let outcome = await observer.wait()
            if case .paired(let device) = outcome {
                clientSas = observer.sasValue ?? ""
                check(device.deviceId == serverStore.deviceId, "paired device id")
                check(clientStore.isTrusted(deviceId: serverStore.deviceId, publicKey: serverStore.identity.keyPair.publicKeyData), "client pinned server key")
            } else {
                check(false, "client pairing failed: \(outcome)")
            }
        }
        // 服务端也知道被配对
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(serverStore.isTrusted(deviceId: clientStore.deviceId, publicKey: clientStore.identity.keyPair.publicKeyData), "server pinned client key")
        check(serverObserver.paired.count == 1, "server delegate paired once")
        check(clientSas.count == 6, "sas shown")

        // 已配对：加密路由请求
        do {
            let response = try await client.request(host: "127.0.0.1", port: port, route: "history/sync", payload: Data("合集".utf8))
            check(response == Data("echo:合集".utf8), "route roundtrip")
        } catch {
            check(false, "paired request failed: \(error)")
        }
        // 未知路由返回 handlerError
        do {
            _ = try await client.request(host: "127.0.0.1", port: port, route: "nope", payload: Data())
            check(false, "unknown route should fail")
        } catch let error as LanLinkError {
            if case .handlerError = error { check(true, "unknown route") } else { check(false, "unknown route error: \(error)") }
        } catch {
            check(false, "unknown route unexpected: \(error)")
        }

        // 第二台手机由 Mac 端确认配对
        do {
            let secondDir = tempDir("client2")
            let secondStore = LanLinkStore(directory: secondDir, defaultDeviceName: "测试手机 2")
            let secondClient = LanLinkClient(store: secondStore)
            let observer = PairObserver(autoApprove: false)
            serverObserver.onPending = { pairing in
                                check(pairing.sas.count == 6, "server pending sas")
                pairing.approve()
            }
            let session = secondClient.startPairing(host: "127.0.0.1", port: port, peerName: "测试 Mac", delegate: observer)
            let first = await observer.wait()
            guard case .sas = first else {
                check(false, "second client expected sas, got \(first)")
                return
            }
            let second = await observer.wait()
            if case .paired = second { check(true, "second client paired by server approve") } else { check(false, "second client pair failed: \(second)") }
            _ = session
            serverObserver.onPending = nil
            let response = try? await secondClient.request(host: "127.0.0.1", port: port, route: "history/sync", payload: Data("ok".utf8))
            check(response == Data("echo:ok".utf8), "second client request")
        }

        // 持久加密会话：一次握手后连续发送单向 NOTIFY 帧，连接保持打开
        let notifyLock = NSLock()
        var receivedNotifies: [String] = []
        var closeEvents: [String] = []
        server.registerNotify(route: "touchpad/control") { request in
            let text = String(data: request.payload, encoding: .utf8) ?? ""
            notifyLock.lock()
            receivedNotifies.append(text)
            notifyLock.unlock()
        }
        func waitCondition(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<100 {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return condition()
        }
        do {
            let session = try await client.openSession(
                host: "127.0.0.1",
                port: port,
                timeout: 5
            ) { error in
                notifyLock.lock()
                closeEvents.append("CLOSED:\(String(describing: error))")
                notifyLock.unlock()
            }
            try await session.send(route: "touchpad/control", payload: Data("one".utf8))
            try await session.send(route: "touchpad/control", payload: Data("two".utf8))
            let arrived = await waitCondition {
                notifyLock.lock()
                defer { notifyLock.unlock() }
                return receivedNotifies == ["one", "two"]
            }
            check(arrived, "persistent notify frames received in order")
            check(!session.isClosed, "session stays open after notify")
            // 持久会话存在时普通请求/响应仍可用
            let response = try await client.request(host: "127.0.0.1", port: port, route: "history/sync", payload: Data("ok".utf8))
            check(response == Data("echo:ok".utf8), "request works alongside persistent session")
            session.close()
            check(session.isClosed, "session closed locally")
            try? await Task.sleep(nanoseconds: 200_000_000)
            notifyLock.lock()
            let localCloseEvents = closeEvents.count
            notifyLock.unlock()
            check(localCloseEvents == 0, "local close does not trigger onClosed")

            // 对端停止时持久会话收到关闭通知
            let remoteSession = try await client.openSession(
                host: "127.0.0.1",
                port: port,
                timeout: 5
            ) { error in
                notifyLock.lock()
                closeEvents.append("CLOSED:\(String(describing: error))")
                notifyLock.unlock()
            }
            try await remoteSession.send(route: "touchpad/control", payload: Data("three".utf8))
            let gotThree = await waitCondition {
                notifyLock.lock()
                defer { notifyLock.unlock() }
                return receivedNotifies.last == "three"
            }
            check(gotThree, "notify before server stop")
            server.stop()
            let gotClose = await waitCondition {
                notifyLock.lock()
                defer { notifyLock.unlock() }
                return !closeEvents.isEmpty
            }
            check(gotClose, "session onClosed triggered when server stops")
            remoteSession.close()
        } catch {
            check(false, "persistent session failed: \(error)")
        }

        // 持久化：重新打开 store 身份和已配对设备不变
        do {
            let reloaded = LanLinkStore(directory: serverDir, defaultDeviceName: "别的名字")
            check(reloaded.deviceId == serverStore.deviceId, "identity persists")
            check(reloaded.trustedDevices.count == serverStore.trustedDevices.count, "trusted persists")
            check(reloaded.isTrusted(deviceId: clientStore.deviceId, publicKey: clientStore.identity.keyPair.publicKeyData), "pinned key persists")
            reloaded.removeTrusted(deviceId: clientStore.deviceId)
            check(!reloaded.isTrusted(deviceId: clientStore.deviceId, publicKey: clientStore.identity.keyPair.publicKeyData), "unpair works")
        }

        // 服务端已移除设备后，客户端请求被拒
        do {
            let freshServer = LanLinkServer(store: LanLinkStore(directory: serverDir, defaultDeviceName: "测试 Mac"), serviceType: "_webfilm-sync._tcp")
            freshServer.register(route: "history/sync") { Data($0.payload) }
            server.stop()
            let newPort = try! await freshServer.start(preferredPort: port)
            do {
                _ = try await client.request(host: "127.0.0.1", port: newPort, route: "history/sync", payload: Data("x".utf8))
                check(false, "removed device should be rejected")
            } catch let error as LanLinkError {
                check(error == .notPaired, "removed device notPaired, got \(error)")
            } catch {
                check(false, "unexpected error \(error)")
            }
            freshServer.stop()
        }

        server.stop()
        try? FileManager.default.removeItem(at: serverDir)
        try? FileManager.default.removeItem(at: clientDir)

        if failures == 0 {
            print("OK: \(checks) checks passed")
            exit(0)
        } else {
            print("FAILED: \(failures) of \(checks) checks")
            exit(1)
        }
    }
}
