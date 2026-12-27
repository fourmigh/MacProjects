import Foundation
import Network

/// 基于 NWConnection 的长度前缀帧连接：4 字节大端长度 + 负载。
/// 内部用一个串行队列保护缓冲区；读必须串行调用（一次握手只读一条）。
final class FrameConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "org.caojun.lanlink.connection")
    private let timerQueue = DispatchQueue(label: "org.caojun.lanlink.timer")
    private let stateLock = NSLock()
    private var buffer = Data()
    private var timeoutWork: DispatchWorkItem?
    private var timedOutFlag = false
    private var closedFlag = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    /// 对端地址（用于配对界面显示）。
    var remoteAddress: String {
        if case let .hostPort(host, port) = connection.endpoint {
            return "\(host):\(port)"
        }
        return String(describing: connection.endpoint)
    }

    var timedOut: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return timedOutFlag
    }

    var isClosed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closedFlag
    }

    /// 连接 host:port，返回已就绪的连接；总超时由 watchdog 控制。
    static func connect(host: String, port: UInt16, timeout: TimeInterval) async throws -> FrameConnection {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw LanLinkError.badRequest("端口不正确")
        }
        let params = NWParameters.tcp
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let fc = FrameConnection(connection: connection)
        fc.armTimeout(timeout)
        do {
            try await fc.start()
        } catch {
            let mapped = fc.mapError(error)
            fc.close()
            throw mapped
        }
        fc.disarmTimeout()
        return fc
    }

    func start() async throws {
        if started { return }
        started = true
        let conn = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            conn.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume()
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: LanLinkError.unreachable(error.localizedDescription))
                case .waiting(let error):
                    resumed = true
                    conn.cancel()
                    continuation.resume(throwing: LanLinkError.unreachable(error.localizedDescription))
                case .cancelled:
                    resumed = true
                    continuation.resume(throwing: LanLinkError.connectionClosed("连接已取消"))
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }
    }

    private var started = false

    /// 给当前阶段设置超时：到点取消连接，挂起的收发会立刻失败。
    func armTimeout(_ seconds: TimeInterval) {
        stateLock.lock()
        timedOutFlag = false
        stateLock.unlock()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            if !self.closedFlag {
                self.timedOutFlag = true
            }
            self.stateLock.unlock()
            self.connection.cancel()
        }
        stateLock.lock()
        timeoutWork?.cancel()
        timeoutWork = work
        stateLock.unlock()
        timerQueue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func disarmTimeout() {
        stateLock.lock()
        timeoutWork?.cancel()
        timeoutWork = nil
        stateLock.unlock()
    }

    func close() {
        stateLock.lock()
        closedFlag = true
        let work = timeoutWork
        timeoutWork = nil
        stateLock.unlock()
        work?.cancel()
        connection.cancel()
    }

    /// 把底层错误映射成通道错误；超时优先。
    func mapError(_ error: Error) -> LanLinkError {
        if timedOut { return .timeout("连接超时") }
        if let link = error as? LanLinkError { return link }
        return .connectionClosed((error as NSError).localizedDescription)
    }

    func sendFrame(_ payload: Data) async throws {
        if payload.count > Wire.maxFrame { throw LanLinkError.payloadTooLarge }
        var frame = Data(capacity: 4 + payload.count)
        Wire.appendUInt32(UInt32(payload.count), to: &frame)
        frame.append(payload)
        let conn = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            conn.send(content: frame, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: LanLinkError.connectionClosed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receiveFrame() async throws -> Data {
        while true {
            if buffer.count >= 4 {
                let length = Int(Wire.uint32(buffer, at: 0))
                if length > Wire.maxFrame { throw LanLinkError.payloadTooLarge }
                if buffer.count >= 4 + length {
                    let start = buffer.startIndex + 4
                    let frame = Data(buffer[start..<(start + length)])
                    buffer.removeSubrange(buffer.startIndex..<(start + length))
                    return frame
                }
            }
            let chunk = try await receiveChunk()
            buffer.append(chunk)
        }
    }

    private func receiveChunk() async throws -> Data {
        let conn = connection
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if let error {
                    continuation.resume(throwing: LanLinkError.connectionClosed(error.localizedDescription))
                } else {
                    continuation.resume(throwing: LanLinkError.connectionClosed(isComplete ? "连接已关闭" : "没有数据"))
                }
            }
        }
    }
}
