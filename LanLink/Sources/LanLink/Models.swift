import Foundation
import Network

/// 通道层错误。错误码与 Android 版保持对应，但文案只用于本地显示。
public enum LanLinkError: Error, LocalizedError, Equatable, Sendable {
    case unreachable(String)
    case connectionClosed(String)
    case timeout(String)
    case notPaired
    case pairingClosed
    case authFailed
    case badVersion
    case badRequest(String)
    case rejected(String)
    case noRoute(String)
    case handlerError(String)
    case payloadTooLarge
    case authenticationFailed
    case internalError(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let m): return m.isEmpty ? "设备无法连接" : m
        case .connectionClosed(let m): return m.isEmpty ? "连接已断开" : m
        case .timeout(let m): return m.isEmpty ? "连接超时" : m
        case .notPaired: return "对方设备未配对"
        case .pairingClosed: return "对方未开启配对"
        case .authFailed: return "身份校验失败"
        case .badVersion: return "协议版本不一致"
        case .badRequest(let m): return m.isEmpty ? "请求格式不正确" : m
        case .rejected(let m): return m.isEmpty ? "配对已被拒绝" : m
        case .noRoute(let m): return "对方没有注册路由：\(m)"
        case .handlerError(let m): return m
        case .payloadTooLarge: return "数据过大"
        case .authenticationFailed: return "加密校验失败"
        case .internalError(let m): return m
        }
    }

    /// 协议里的错误码，与 Android 版一致。
    var code: UInt8 {
        switch self {
        case .notPaired: return 1
        case .pairingClosed: return 2
        case .authFailed: return 3
        case .badVersion: return 4
        case .badRequest: return 5
        case .timeout: return 6
        case .rejected: return 7
        case .noRoute: return 8
        case .handlerError: return 9
        case .payloadTooLarge: return 10
        case .authenticationFailed: return 11
        case .unreachable, .connectionClosed, .internalError: return 12
        }
    }

    static func fromCode(_ code: UInt8, message: String) -> LanLinkError {
        switch code {
        case 1: return .notPaired
        case 2: return .pairingClosed
        case 3: return .authFailed
        case 4: return .badVersion
        case 5: return .badRequest(message)
        case 6: return .timeout(message)
        case 7: return .rejected(message)
        case 8: return .noRoute(message)
        case 9: return .handlerError(message)
        case 10: return .payloadTooLarge
        case 11: return .authenticationFailed
        default: return .internalError(message)
        }
    }
}

/// 已配对设备：保存对方的长期公钥，用来双向认证。
public struct TrustedDevice: Equatable, Sendable, Identifiable {
    public let deviceId: String
    public var deviceName: String
    public let publicKey: Data
    public let pairedAt: Int64

    public var id: String { deviceId }

    public init(deviceId: String, deviceName: String, publicKey: Data, pairedAt: Int64) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.publicKey = publicKey
        self.pairedAt = pairedAt
    }
}

/// 局域网里发现或手动添加的对端设备。
public struct LinkPeer: Equatable, Sendable {
    public let deviceId: String
    public let deviceName: String
    public let host: String?
    public let port: UInt16?

    public init(deviceId: String = "", deviceName: String, host: String, port: UInt16) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.host = host
        self.port = port
    }
}

/// 服务端收到的业务请求：内容对通道模块是不透明字节。
public struct LinkRequest: Sendable {
    public let peerDeviceId: String
    public let peerDeviceName: String
    public let route: String
    public let payload: Data
}

/// 一次待确认的配对请求（服务端）。
public final class PendingPairing: @unchecked Sendable {
    public let id: String
    public let deviceId: String
    public let deviceName: String
    public let host: String
    public let port: UInt16
    /// 两端显示的 6 位数字（SAS），用户比对一致后任一端点允许即可。
    public let sas: String

    private let approveAction: () -> Void
    private let rejectAction: () -> Void
    private let lock = NSLock()
    private var resolved = false
    private var onResolved: (() -> Void)?

    init(
        id: String,
        deviceId: String,
        deviceName: String,
        host: String,
        port: UInt16,
        sas: String,
        onResolved: @escaping () -> Void,
        approve: @escaping () -> Void,
        reject: @escaping () -> Void
    ) {
        self.id = id
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.host = host
        self.port = port
        self.sas = sas
        self.onResolved = onResolved
        self.approveAction = approve
        self.rejectAction = reject
    }

    public func approve() { resolve(approveAction) }
    public func reject() { resolve(rejectAction) }

    private func resolve(_ action: () -> Void) {
        lock.lock()
        if resolved {
            lock.unlock()
            return
        }
        resolved = true
        let callback = onResolved
        onResolved = nil
        lock.unlock()
        action()
        callback?()
    }
}

/// 客户端发起的配对会话：收到 SAS 后由界面调用 approve / reject / cancel。
public final class PairingSession: @unchecked Sendable {
    public let peerName: String
    public let peerHost: String
    public let peerPort: UInt16

    private let gate: PairingGate
    private let onResolved: () -> Void

    init(
        peerName: String,
        peerHost: String,
        peerPort: UInt16,
        gate: PairingGate,
        onResolved: @escaping () -> Void
    ) {
        self.peerName = peerName
        self.peerHost = peerHost
        self.peerPort = peerPort
        self.gate = gate
        self.onResolved = onResolved
    }

    /// 用户确认两端数字一致：允许配对。
    public func approve() {
        if gate.resolve(.localApprove) { onResolved() }
    }

    /// 用户拒绝或取消配对。
    public func reject() {
        if gate.resolve(.localReject) { onResolved() }
    }

    public func cancel() { reject() }
}

/// 服务端生命周期与配对状态回调（主线程回调）。
public protocol LanLinkServerDelegate: AnyObject {
    func serverDidStart(port: UInt16)
    func serverDidStop(error: String?)
    func serverDidReceivePairingRequest(_ pairing: PendingPairing)
    func serverDidPair(_ device: TrustedDevice)
    func serverDidFinishPairing(_ pairing: PendingPairing)
}

public extension LanLinkServerDelegate {
    func serverDidStop(error: String?) {}
    func serverDidPair(_ device: TrustedDevice) {}
    func serverDidFinishPairing(_ pairing: PendingPairing) {}
}

/// 客户端配对回调（主线程回调）。
public protocol LanLinkPairingDelegate: AnyObject {
    /// 握手完成，可以显示 6 位数字让用户和另一端比对。
    func pairing(_ session: PairingSession, didReceiveSas sas: String)
    func pairing(_ session: PairingSession, didPair device: TrustedDevice)
    func pairing(_ session: PairingSession, didReject reason: String)
    func pairing(_ session: PairingSession, didFail error: LanLinkError)
}

/// 发现回调（主线程回调）。
public protocol LanLinkDiscoveryDelegate: AnyObject {
    func discoveryDidUpdate(_ peers: [LinkPeer])
}

// MARK: - 内部：配对决策闸门

enum GateOutcome: Sendable {
    case localApprove
    case localReject
    case remoteAccept
    case remoteReject(String)
    case timeout
    case closed
}

/// 只接受第一个结果的闸门：用户操作、对端消息、超时三者谁先到算谁。
final class PairingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<GateOutcome, Never>?
    private var pending: GateOutcome?

    /// 返回 false 表示已经有结果，本次忽略。
    @discardableResult
    func resolve(_ outcome: GateOutcome) -> Bool {
        lock.lock()
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(returning: outcome)
            return true
        }
        if pending != nil {
            lock.unlock()
            return false
        }
        pending = outcome
        lock.unlock()
        return true
    }

    func wait() async -> GateOutcome {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let pending {
                self.pending = nil
                lock.unlock()
                continuation.resume(returning: pending)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }
}
