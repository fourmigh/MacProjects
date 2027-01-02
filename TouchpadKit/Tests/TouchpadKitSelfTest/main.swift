import AppKit
import CoreGraphics
import Foundation
@testable import TouchpadKit
import GestureKit
import LanLink
import PlayerKit

var failures = 0
var checks = 0

func check(_ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL \(file):\(line) \(message)")
    }
}

func checkEqual<T: Equatable>(_ a: T, _ b: T, _ message: String = "", file: StaticString = #file, line: UInt = #line) {
    checks += 1
    if a != b {
        failures += 1
        print("FAIL \(file):\(line) \(message): \(a) != \(b)")
    }
}

@MainActor
final class FakePlayer: TouchpadPlayerTarget {
    var positionMs: Int64 = 1_000
    var durationMs: Int64 = 60_000
    var brightnessDeltas: [Float] = []
    var volumeDeltas: [Float] = []
    var seeks: [Int64] = []
    var hints: [String] = []
    var playPauseCount = 0

    func adjustBrightness(delta: Float) { brightnessDeltas.append(delta) }
    func adjustVolume(delta: Float) { volumeDeltas.append(delta) }
    func seekFromGesture(toMs targetMs: Int64) { seeks.append(targetMs) }
    func showGestureHint(_ text: String) { hints.append(text) }
    func togglePlay() { playPauseCount += 1 }
}

@MainActor
final class FakeWindowController: TouchpadWindowControlling {
    var actions: [WindowGestureAction] = []
    func perform(_ action: WindowGestureAction) { actions.append(action) }
}

@MainActor
final class FakeMouseInjector: TouchpadMouseInjecting {
    var moves: [(Float, Float)] = []
    var scrolls: [(Float, Float)] = []
    var leftClicks = 0
    var rightClicks = 0

    func move(dx: Float, dy: Float) { moves.append((dx, dy)) }
    func leftClick() { leftClicks += 1 }
    func rightClick() { rightClicks += 1 }
    func scroll(deltaX: Float, deltaY: Float) { scrolls.append((deltaX, deltaY)) }
}

func data(_ bytes: [UInt8]) -> Data { Data(bytes) }

func testProtocolDecode() {
    checkEqual(TouchpadProtocol.route, "touchpad/control", "route")
    checkEqual(TouchpadProtocol.configRoute, "touchpad/config", "config route")
    checkEqual(TouchpadProtocol.version, 1, "version")
    checkEqual(TouchpadConfig.current.protocolVersion, 1, "config protocol version")
    checkEqual(TouchpadConfig.current.seekRangeSeconds, 120, "config seek range")
    check(TouchpadConfig.current.supportedActions.contains("mouseScroll"), "config action names")
    do {
        let encoded = try TouchpadConfig.current.encode()
        let decoded = try JSONDecoder().decode(TouchpadConfig.self, from: encoded)
        checkEqual(decoded, TouchpadConfig.current, "config json roundtrip")
    } catch {
        check(false, "config encode failed: \\(error)")
    }

    do {
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x01, 0x3F, 0x00, 0x00, 0x00])), .brightnessDelta(0.5), "brightness")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x02, 0xBF, 0x00, 0x00, 0x00])), .volumeDelta(-0.5), "volume")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x03])), .seekBegin, "seek begin")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x04, 0xBF, 0x00, 0x00, 0x00])), .seekMove(ratio: -0.5), "seek move")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x05, 0x01])), .seekEnd(commit: true), "seek end commit")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x05, 0x00])), .seekEnd(commit: false), "seek end cancel")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x06])), .playPause, "play pause")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x07, 0x01])), .fullScreen(enter: true), "fullscreen enter")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x07, 0x00])), .fullScreen(enter: false), "fullscreen exit")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x08])), .minimizeWindow, "minimize")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x09])), .closeWindow, "close")
        checkEqual(
            try TouchpadProtocol.decode(data([0x01, 0x0A, 0x3F, 0x00, 0x00, 0x00, 0xBF, 0x00, 0x00, 0x00])),
            .mouseMove(dx: 0.5, dy: -0.5),
            "mouse move"
        )
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x0B])), .leftClick, "left click")
        checkEqual(try TouchpadProtocol.decode(data([0x01, 0x0C])), .rightClick, "right click")
        checkEqual(
            try TouchpadProtocol.decode(data([0x01, 0x0D, 0x3F, 0x00, 0x00, 0x00, 0xBF, 0x00, 0x00, 0x00])),
            .mouseScroll(deltaX: 0.5, deltaY: -0.5),
            "mouse scroll"
        )
    } catch {
        check(false, "unexpected decode error: \(error)")
    }

    let malformed: [([UInt8], TouchpadProtocolError)] = [
        ([], .frameTooShort(0)),
        ([0x01], .frameTooShort(1)),
        ([0x02, 0x06], .unsupportedVersion(2)),
        ([0x01, 0x7F], .unknownAction(0x7F)),
        ([0x01, 0x01, 0x3F, 0x00], .invalidLength(expected: 6, actual: 4)),
        ([0x01, 0x06, 0x00], .invalidLength(expected: 2, actual: 3)),
        ([0x01, 0x05, 0x02], .invalidBool(2)),
        ([0x01, 0x0A, 0x3F, 0x00, 0x00, 0x00], .invalidLength(expected: 10, actual: 6)),
        ([0x01, 0x0D, 0x3F, 0x00, 0x00, 0x00], .invalidLength(expected: 10, actual: 6)),
        ([0x01, 0x0B, 0x00], .invalidLength(expected: 2, actual: 3)),
    ]
    for (bytes, expected) in malformed {
        do {
            _ = try TouchpadProtocol.decode(data(bytes))
            check(false, "should reject \(bytes)")
        } catch let error as TouchpadProtocolError {
            checkEqual(error, expected, "malformed \(bytes)")
        } catch {
            check(false, "wrong error \(error) for \(bytes)")
        }
    }
}

@MainActor
func testExecutor() {
    let player = FakePlayer()
    let window = FakeWindowController()
    let mouse = FakeMouseInjector()
    let executor = TouchpadActionExecutor(
        playerProvider: { player },
        windowController: window,
        mouseInjector: mouse
    )

    executor.execute(.brightnessDelta(0.25))
    executor.execute(.volumeDelta(-0.1))
    executor.execute(.playPause)
    checkEqual(player.brightnessDeltas, [0.25], "brightness forwarded")
    checkEqual(player.volumeDeltas, [-0.1], "volume forwarded")
    checkEqual(player.playPauseCount, 1, "play pause forced")

    // 快进：整屏宽度 120 秒，起点 1s + 0.25 * 120s = 31s
    executor.execute(.seekBegin)
    executor.execute(.seekMove(ratio: 0.25))
    checkEqual(player.seeks, [], "seek not committed yet")
    checkEqual(player.hints.last, PlayerStrings.gestureSeekForward(formatDuration(30_000)), "seek forward hint")
    executor.execute(.seekEnd(commit: true))
    checkEqual(player.seeks, [31_000], "seek committed")

    // 取消不提交；目标超出时长时夹到 duration
    executor.execute(.seekBegin)
    executor.execute(.seekMove(ratio: 1))
    executor.execute(.seekEnd(commit: false))
    checkEqual(player.seeks, [31_000], "cancelled seek not committed")
    executor.execute(.seekBegin)
    executor.execute(.seekMove(ratio: 1))
    executor.execute(.seekEnd(commit: true))
    checkEqual(player.seeks, [31_000, 60_000], "seek clamped to duration")

    executor.execute(.fullScreen(enter: true))
    executor.execute(.fullScreen(enter: false))
    executor.execute(.minimizeWindow)
    executor.execute(.closeWindow)
    checkEqual(
        window.actions,
        [.enterFullScreen, .exitFullScreen, .minimizeWindow, .closeWindow],
        "window actions"
    )

    executor.execute(.mouseMove(dx: 0.1, dy: -0.2))
    executor.execute(.leftClick)
    executor.execute(.rightClick)
    executor.execute(.mouseScroll(deltaX: 0.3, deltaY: -0.4))
    checkEqual(mouse.moves.count, 1, "mouse move count")
    checkEqual(mouse.moves.first?.0 ?? 0, 0.1, "mouse move dx")
    checkEqual(mouse.moves.first?.1 ?? 0, -0.2, "mouse move dy")
    checkEqual(mouse.leftClicks, 1, "left click")
    checkEqual(mouse.rightClicks, 1, "right click")
    checkEqual(mouse.scrolls.count, 1, "scroll count")
    checkEqual(mouse.scrolls.first?.0 ?? 0, 0.3, "scroll dx")
    checkEqual(mouse.scrolls.first?.1 ?? 0, -0.4, "scroll dy")

    // 没有播放器会话时：播放器动作忽略，鼠标和窗口动作仍可执行
    let emptyWindow = FakeWindowController()
    let emptyMouse = FakeMouseInjector()
    let emptyExecutor = TouchpadActionExecutor(
        playerProvider: { nil },
        windowController: emptyWindow,
        mouseInjector: emptyMouse
    )
    emptyExecutor.execute(.brightnessDelta(0.5))
    emptyExecutor.execute(.seekBegin)
    emptyExecutor.execute(.seekMove(ratio: 0.5))
    emptyExecutor.execute(.seekEnd(commit: true))
    emptyExecutor.execute(.playPause)
    emptyExecutor.execute(.leftClick)
    emptyExecutor.execute(.minimizeWindow)
    checkEqual(emptyMouse.leftClicks, 1, "mouse works without player")
    checkEqual(emptyWindow.actions, [.minimizeWindow], "window works without player")
}

@MainActor
func testMouseMapping() {
    let size = CGSize(width: 2_000, height: 1_000)
    let point = CGEventMouseInjector.movedPoint(
        from: CGPoint(x: 100, y: 200),
        dx: 0.25,
        dy: -0.1,
        screenSize: size,
        scale: 1
    )
    check(abs(point.x - 600) < 0.001 && abs(point.y - 100) < 0.001, "moved point")

    let scroll = CGEventMouseInjector.scrollDeltas(dx: 0.1, dy: -0.2, screenSize: size, scale: 1.5)
    checkEqual(scroll.vertical, -300, "scroll vertical")
    checkEqual(scroll.horizontal, 300, "scroll horizontal")
}

enum RoutePairOutcome {
    case paired
    case rejected(String)
    case failed(String)
}

final class RoutePairObserver: LanLinkPairingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RoutePairOutcome, Never>?
    private var terminal: RoutePairOutcome?

    func wait() async -> RoutePairOutcome {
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

    private func finish(_ outcome: RoutePairOutcome) {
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
        session.approve()
    }

    func pairing(_ session: PairingSession, didPair device: TrustedDevice) {
        finish(.paired)
    }

    func pairing(_ session: PairingSession, didReject reason: String) {
        finish(.rejected(reason))
    }

    func pairing(_ session: PairingSession, didFail error: LanLinkError) {
        finish(.failed(String(describing: error)))
    }
}

func tempDir(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("touchpad-selftest-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func encode(_ action: TouchpadAction) -> Data {
    func float(_ value: Float) -> [UInt8] {
        let bits = value.bitPattern
        return [
            UInt8((bits >> 24) & 0xFF),
            UInt8((bits >> 16) & 0xFF),
            UInt8((bits >> 8) & 0xFF),
            UInt8(bits & 0xFF),
        ]
    }
    let bytes: [UInt8]
    switch action {
    case .brightnessDelta(let delta):
        bytes = [0x01, 0x01] + float(delta)
    case .volumeDelta(let delta):
        bytes = [0x01, 0x02] + float(delta)
    case .seekBegin:
        bytes = [0x01, 0x03]
    case .seekMove(let ratio):
        bytes = [0x01, 0x04] + float(ratio)
    case .seekEnd(let commit):
        bytes = [0x01, 0x05, commit ? 0x01 : 0x00]
    case .playPause:
        bytes = [0x01, 0x06]
    case .fullScreen(let enter):
        bytes = [0x01, 0x07, enter ? 0x01 : 0x00]
    case .minimizeWindow:
        bytes = [0x01, 0x08]
    case .closeWindow:
        bytes = [0x01, 0x09]
    case .mouseMove(let dx, let dy):
        bytes = [0x01, 0x0A] + float(dx) + float(dy)
    case .leftClick:
        bytes = [0x01, 0x0B]
    case .rightClick:
        bytes = [0x01, 0x0C]
    case .mouseScroll(let dx, let dy):
        bytes = [0x01, 0x0D] + float(dx) + float(dy)
    }
    return Data(bytes)
}

@MainActor
func testServiceRoute() async {
    let serverDir = tempDir("server")
    let clientDir = tempDir("client")
    defer {
        try? FileManager.default.removeItem(at: serverDir)
        try? FileManager.default.removeItem(at: clientDir)
    }
    let serverStore = LanLinkStore(directory: serverDir, defaultDeviceName: "触摸板测试 Mac")
    let clientStore = LanLinkStore(directory: clientDir, defaultDeviceName: "触摸板测试手机")
    let server = LanLinkServer(store: serverStore, serviceType: "_touchpad-selftest._tcp")
    let port: UInt16
    do {
        port = try await server.start(preferredPort: 53988)
    } catch {
        check(false, "touchpad test server start failed: \(error)")
        return
    }
    let client = LanLinkClient(store: clientStore)
    let observer = RoutePairObserver()
    client.startPairing(host: "127.0.0.1", port: port, peerName: "触摸板测试 Mac", delegate: observer)
    let outcome = await observer.wait()
    guard case .paired = outcome else {
        check(false, "touchpad test pairing failed: \(outcome)")
        server.stop()
        return
    }
    // 等 Mac 端收到配对完成回调，确保后续会话被信任
    try? await Task.sleep(nanoseconds: 300_000_000)

    let player = FakePlayer()
    let window = FakeWindowController()
    let mouse = FakeMouseInjector()
    let executor = TouchpadActionExecutor(
        playerProvider: { player },
        windowController: window,
        mouseInjector: mouse
    )
    let negotiatedConfig = TouchpadConfig(
        protocolVersion: Int(TouchpadProtocol.version),
        seekRangeSeconds: 90,
        supportedActions: ["brightnessDelta", "volumeDelta", "playPause"]
    )
    TouchpadService(executor: executor, config: negotiatedConfig).register(on: server)

    do {
        let payload = try await client.request(
            host: "127.0.0.1",
            port: port,
            route: TouchpadProtocol.configRoute,
            payload: Data()
        )
        let decoded = try JSONDecoder().decode(TouchpadConfig.self, from: payload)
        checkEqual(decoded, negotiatedConfig, "config route returns negotiated config")
    } catch {
        check(false, "config route failed: \\(error)")
    }

    func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return condition()
    }

    do {
        let session = try await client.openSession(host: "127.0.0.1", port: port, timeout: 5)
        try await session.send(route: TouchpadProtocol.route, payload: encode(.brightnessDelta(0.25)))
        // 非法帧应被丢弃，但连接保持可用
        try await session.send(route: TouchpadProtocol.route, payload: Data([0x01, 0x7F]))
        try await session.send(route: TouchpadProtocol.route, payload: encode(.playPause))
        try await session.send(route: TouchpadProtocol.route, payload: encode(.volumeDelta(-0.5)))
        let arrived = await waitUntil {
            player.brightnessDeltas == [0.25]
                && player.playPauseCount == 1
                && player.volumeDeltas == [-0.5]
        }
        check(arrived, "touchpad route decoded and dispatched in order")
        check(!session.isClosed, "malformed touchpad frame keeps session open")
        session.close()
        check(session.isClosed, "touchpad session closes locally")
    } catch {
        check(false, "touchpad route session failed: \(error)")
    }
    server.stop()
}

@main
struct TouchpadKitSelfTest {
    @MainActor
    static func main() async {
        testProtocolDecode()
        testExecutor()
        testMouseMapping()
        await testServiceRoute()
        if failures == 0 {
            print("OK: \(checks) checks passed")
            exit(0)
        } else {
            print("FAILED: \(failures) of \(checks) checks")
            exit(1)
        }
    }
}
