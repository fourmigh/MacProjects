import Foundation
import LanLink

/// 在 LanLink 服务端注册 `touchpad/control` 持久会话通知路由：
/// 收到手机发来的动作帧后解码并在主线程按到达顺序交给 `TouchpadActionExecutor` 执行。
public final class TouchpadService: @unchecked Sendable {
    public static let route = TouchpadProtocol.route

    private let executor: TouchpadActionExecutor
    private let config: TouchpadConfig
    private let lock = NSLock()
    private var queue: [TouchpadAction] = []
    private var draining = false

    public init(executor: TouchpadActionExecutor, config: TouchpadConfig = .current) {
        self.executor = executor
        self.config = config
    }

    public func register(on server: LanLinkServer) {
        let config = self.config
        server.register(route: TouchpadProtocol.configRoute) { _ in
            try config.encode()
        }
        server.registerNotify(route: Self.route) { [self] request in
            guard let action = try? TouchpadProtocol.decode(request.payload) else { return }
            enqueue(action)
        }
    }

    /// 网络线程只负责入队，主线程上的单个 drain 循环按 FIFO 执行，
    /// 保证一次手势产生的连续动作（SeekBegin/Move/End、鼠标移动等）不会被乱序调度。
    private func enqueue(_ action: TouchpadAction) {
        lock.lock()
        queue.append(action)
        if draining {
            lock.unlock()
            return
        }
        draining = true
        lock.unlock()
        Task { @MainActor [self] in
            drain()
        }
    }

    @MainActor
    private func drain() {
        while true {
            lock.lock()
            guard !queue.isEmpty else {
                draining = false
                lock.unlock()
                return
            }
            let action = queue.removeFirst()
            lock.unlock()
            executor.execute(action)
        }
    }
}
