import Foundation
import Network

/// 简单的网络状态监听：用于判断当前是否连接 Wi-Fi（自动下载只在此条件下触发）。
@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var isWifi = false
    @Published private(set) var isConnected = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "org.caojun.webfilm.NetworkMonitor")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            DispatchQueue.main.async {
                self?.isConnected = connected
                self?.isWifi = wifi
            }
        }
        monitor.start(queue: queue)
    }

    deinit {
        monitor.cancel()
    }
}
