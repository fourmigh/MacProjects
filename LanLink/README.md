# LanLink（macOS）

局域网加密通道模块，独立 Swift Package，产品 `LanLink`，macOS 13+，只用 Network.framework 和 CryptoKit。
只做「被发现/被连接 → 首次数字比对配对 → 之后在加密通道里收发不透明字节」，**不包含任何业务数据格式**。

与 Android 版 [`AndroidProjects/LanLink`](../../AndroidProjects/LanLink/README.md) 线协议逐字节一致，可以互相发现、配对和收发。

## 特性

- **设备身份**：`LanLinkStore` 在宿主传入的目录里维护 `lanlink.json`（权限 0600）：`deviceId`、设备名、长期 ECDH P-256 密钥对、已配对设备（`deviceId` + 名称 + 对方长期公钥）。
- **服务端广播**：`LanLinkServer.start()` 监听 TCP 端口并通过 Bonjour 广播（服务类型由宿主传入；WebFilm 用 `_webfilm-sync._tcp`），端口默认 51888，占用时顺延 20 个。
- **数字比对配对（SAS）**：`LanLinkServerDelegate.serverDidReceivePairingRequest(_:)` 收到 `PendingPairing`（含 6 位 `sas`）；任意一端 `approve()` 即完成，`reject()` 拒绝，120 秒未确认自动失效。
- **加密通道**：ECDH P-256（临时 + 长期交叉混合）→ HKDF-SHA256 → AES-256-GCM；已配对公钥固定，未配对设备直接拒绝。
- **路由**：`register(route:) { LinkRequest throws -> Data }`，负载对模块不透明；业务处理抛错会以错误响应返回给对端。
- **持久加密会话与单向通知**：`registerNotify(route:) { LinkRequest -> Void }` 只接收不响应，适合手机触摸板/遥控器等连续动作流；
  服务端一次握手后循环读帧，首帧后解除 20 秒超时；`openSession(...)` 返回 `LanLinkSession`，可连续 `send(route:payload:)` 发送
  `NOTIFY` 帧，连接保持打开直到本端 `close()` 或对端断开；同一服务端可同时处理普通 request 和持久会话。
- **客户端**：`LanLinkClient.request(host:port:route:payload:)` 走已配对加密会话；`openSession(...)` 建立持久会话；
  `startPairing(...)` 发起配对并由 `LanLinkPairingDelegate` 回调 SAS / 结果。

## 结构

```
Sources/LanLink/
├── Models.swift      # 错误、TrustedDevice、LinkPeer、LinkRequest、PendingPairing、PairingSession、回调协议
├── Crypto.swift      # ECDH P-256、HKDF-SHA256、HMAC、AES-256-GCM、SAS
├── Handshake.swift   # 线协议编解码 Wire、握手派生 Handshake、加密通道 EncryptedChannel
├── Framing.swift     # NWConnection 长度前缀帧 + 收发超时 watchdog
├── Store.swift       # LanLinkStore：身份、密钥、已配对设备持久化
├── Server.swift      # 监听 + Bonjour 广播 + 配对闸门 + 加密路由
└── Client.swift      # 配对会话与加密路由请求
```

## 使用

```swift
let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("WebFilm", isDirectory: true)
let store = LanLinkStore(directory: directory, defaultDeviceName: Host.current().localizedName ?? "Mac")
let server = LanLinkServer(store: store, serviceType: "_webfilm-sync._tcp")
server.delegate = myDelegate            // 主线程回调：启动、待确认配对、配对完成
server.register(route: "history/sync") { request in
    // request.peerDeviceId / peerDeviceName / payload（不透明字节）
    return handleBusiness(request.payload)
}
// 持久会话单向通知：只回调、不返回响应，处理抛错也不会断开连接
server.registerNotify(route: "touchpad/control") { request in
    handleAction(request.payload)
}
let port = try await server.start()      // 默认 51888

// 另一个已配对会话（客户端角色，Mac 上也可用）：
let client = LanLinkClient(store: store)
let response = try await client.request(host: host, port: port, route: "history/sync", payload: bytes)

// 持久会话：一次握手后连续发送 NOTIFY，直到 close() 或对端断开；onClosed 在主线程回调
let session = try await client.openSession(host: host, port: port) { error in
    // 对端断开/连接异常；本端主动 close() 不回调
}
try await session.send(route: "touchpad/control", payload: actionBytes)
session.close()
```

宿主应用需要在自己的 `Info.plist` 里声明：

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>用于在同一 Wi-Fi 下与另一台设备同步数据。</string>
<key>NSBonjourServices</key>
<array><string>_webfilm-sync._tcp</string></array>
```

首次开启服务时 macOS 会请求「本地网络」权限，需要用户允许；若系统开启了应用防火墙，也可能询问是否允许传入连接。

## 配对与安全

1. 客户端 `HELLO(intent=pair)`（长期公钥 + 临时公钥）→ 服务端 `HELLO_ACK`（长期公钥 + 临时公钥）。
2. 双方计算 `ikm = ee || ss || es || se`、`th = SHA-256("webfilm-lanlink-v1" || HELLO || HELLO_ACK)`、`prk = HKDF-Extract(salt=th, ikm)`，派生 `auth / c2s / s2c / sas`；SAS 为 4 字节大端整数 `% 1_000_000` 补零 6 位。
3. 交换 HMAC 认证帧并校验后，两端显示同一个 SAS；中间人场景两端 SAS 不同，用户比对可发现。
4. 任一端 `approve()` 发送 `PAIR_ACCEPT`（HMAC 认证）；客户端确认时服务端持久化公钥并回 `PAIR_ACCEPT`；服务端确认时客户端持久化公钥并回 `PAIR_ACCEPT`，服务端等待该确认；最后一刻对端拒绝会回滚。
5. 会话：服务端只接受公钥已固定的设备；客户端也校验 `HELLO_ACK` 公钥与本地已配对记录一致；之后所有帧为 `nonce(12) || AES-256-GCM(密文+tag)`，计数器严格递增。
6. 加密通道内帧类型：`0x20 REQUEST`（route + payload）、`0x21 RESPONSE`（status + payload）、`0x22 NOTIFY`（route + payload，单向无响应）。
   服务端收到 `NOTIFY` 后调用 `registerNotify` 注册的处理器；未知路由或处理器异常静默忽略，连接保持。持久会话在服务端 `stop()` 时会主动关闭所有活动连接，客户端 `onClosed` 触发。

线协议与错误码见 Android 版 README（两端一致）。

## 测试

命令行工具链不带 XCTest，用独立可执行程序自测：

```bash
swift run LanLinkSelfTest
```

覆盖：HKDF/SAS/AES-GCM、中间人 SAS 不一致、**跨端互操作固定向量**（与 Android 版 `LanLinkTest` 使用同一组固定密钥和期望值）、未配对请求被拒、拒绝配对、客户端确认配对、Mac 端确认配对、已配对加密路由往返、未知路由、持久化与移除设备后再次被拒；
持久会话覆盖连续 NOTIFY、与普通 request 共存、主动 close 不回调、服务端停止触发 `onClosed`。

## 与其他平台的差异

- Mac 端主要承担「服务端（广播 + 被连接）」角色；Bonjour 浏览请由客户端平台实现（Android 版已提供 `LanLinkDiscovery`）。
- Mac 端没有 `MainThreadExecutor`，回调和 `start()`/`request()` 都在主线程调度，`LanLinkServerDelegate` / `LanLinkPairingDelegate` 在主线程回调。
