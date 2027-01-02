import AppKit
import Foundation
import SwiftUI
import LanLink
import PlayerKit
import TouchpadKit

/// 观看历史同步（macOS 端作为同步中心）。
///
/// 这里只放 WebFilm 自己的业务：通过 LanLink 的 `history/sync` 路由收发历史快照并合并。
/// 设备发现、加密通道、数字比对配对、已配对设备列表都由 `LanLink` 模块负责。
@MainActor
final class HistorySyncService: ObservableObject, LanLinkServerDelegate {
    static let shared = HistorySyncService()
    static let route = "history/sync"
    static let serviceType = "_webfilm-sync._tcp"
    static let enabledKey = "webfilm.lan_sync_enabled"

    let store: LanLinkStore
    let server: LanLinkServer

    @Published var enabled: Bool = false
    @Published private(set) var running: Bool = false
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var pending: [PendingPairing] = []
    @Published private(set) var pairedDevices: [TrustedDevice] = []
    @Published private(set) var lastSyncText: String = ""
    @Published var errorText: String = ""

    private weak var controller: BrowserController?
    private var attached = false
    private var touchpadService: TouchpadService?
    private let defaults: UserDefaults

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let directory = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!.appendingPathComponent("WebFilm", isDirectory: true)
        let name = Host.current().localizedName ?? "Mac"
        let store = LanLinkStore(directory: directory, defaultDeviceName: name)
        store.deviceName = name
        self.store = store
        self.server = LanLinkServer(store: store, serviceType: Self.serviceType)
    }

    /// 由 BrowserController 创建后调用一次：挂上业务路由并恢复开关。
    func attach(controller: BrowserController) {
        self.controller = controller
        guard !attached else { return }
        attached = true
        server.delegate = self
        let historyStore = controller.historyStore
        server.register(route: Self.route) { [weak self] request in
            guard let remote = historyStore.decodeSnapshot(from: request.payload) else {
                throw LanLinkError.handlerError("无法解析历史快照")
            }
            let merged = historyStore.mergeRemote(remote)
            let response = historyStore.encodeSnapshot(merged)
            let deviceName = request.peerDeviceName.isEmpty ? "Android 设备" : request.peerDeviceName
            Task { @MainActor [weak self] in
                self?.didMerge(deviceName: deviceName)
            }
            return response
        }
        // 无线触摸板复用同一个加密服务和配对列表，业务路由独立为 touchpad/control。
        let touchpadExecutor = TouchpadActionExecutor(
            playerProvider: { PlayerHost.shared.session },
            windowProvider: {
                NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first
            },
            closePlayer: { PlayerHost.shared.close() }
        )
        let service = TouchpadService(executor: touchpadExecutor)
        service.register(on: server)
        touchpadService = service
        pairedDevices = store.trustedDevices
        let saved = defaults.bool(forKey: Self.enabledKey)
        enabled = saved
        if saved { startServer() }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
        if value {
            startServer()
        } else {
            stopServer()
        }
    }

    private func startServer() {
        guard !running else { return }
        errorText = ""
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.server.start(preferredPort: LanLinkServer.defaultPort)
            } catch {
                self.errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.running = false
            }
        }
    }

    private func stopServer() {
        server.stop()
        running = false
        port = 0
        pending = []
    }

    func unpair(_ device: TrustedDevice) {
        store.removeTrusted(deviceId: device.deviceId)
        pairedDevices = store.trustedDevices
    }

    private func didMerge(deviceName: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        lastSyncText = LF("sync.last", "上次同步：%1$@ · %2$@", deviceName, formatter.string(from: Date()))
        controller?.historyDidSyncFromRemote(deviceName: deviceName)
    }

    // MARK: - LanLinkServerDelegate（主线程回调）

    nonisolated func serverDidStart(port: UInt16) {
        Task { @MainActor [weak self] in
            self?.running = true
            self?.port = port
            self?.errorText = ""
        }
    }

    nonisolated func serverDidStop(error: String?) {
        Task { @MainActor [weak self] in
            self?.running = false
            self?.port = 0
            if let error { self?.errorText = error }
        }
    }

    nonisolated func serverDidReceivePairingRequest(_ pairing: PendingPairing) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !self.pending.contains(where: { $0.id == pairing.id }) {
                self.pending.append(pairing)
            }
        }
    }

    nonisolated func serverDidPair(_ device: TrustedDevice) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pairedDevices = self.store.trustedDevices
            self.errorText = ""
        }
    }

    nonisolated func serverDidFinishPairing(_ pairing: PendingPairing) {
        Task { @MainActor [weak self] in
            self?.pending.removeAll { $0.id == pairing.id }
        }
    }
}
