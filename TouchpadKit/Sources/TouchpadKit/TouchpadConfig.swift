import Foundation

/// 触摸板配置协商：Mac 作为动作执行方，通过 `touchpad/config` 返回自己的执行参数和已支持动作。
/// Android 端据此计算快进提示时间、过滤不支持的动作；老版本对端拿不到配置时回退默认值。
public struct TouchpadConfig: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    /// 整屏宽度对应的快进/快退时长（秒）。
    public var seekRangeSeconds: Double
    /// 本端支持的动作名，与 `TouchpadAction` 的语义一一对应。
    public var supportedActions: [String]

    public init(
        protocolVersion: Int = Int(TouchpadProtocol.version),
        seekRangeSeconds: Double = TouchpadConfig.defaultSeekRangeSeconds,
        supportedActions: [String] = TouchpadConfig.allActionNames
    ) {
        self.protocolVersion = protocolVersion
        self.seekRangeSeconds = seekRangeSeconds
        self.supportedActions = supportedActions
    }

    public static let defaultSeekRangeSeconds: Double = 120

    public static let allActionNames: [String] = [
        "brightnessDelta",
        "volumeDelta",
        "seekBegin",
        "seekMove",
        "seekEnd",
        "playPause",
        "fullScreen",
        "minimizeWindow",
        "closeWindow",
        "mouseMove",
        "leftClick",
        "rightClick",
        "mouseScroll",
    ]

    /// 当前 Mac 端使用的配置。修改这里即可让 Android 端按新的执行参数计算提示和过滤能力；
    /// 动作协议本身仍由 `TouchpadProtocol` 的版本与类型定义。
    public static let current = TouchpadConfig(
        protocolVersion: Int(TouchpadProtocol.version),
        seekRangeSeconds: defaultSeekRangeSeconds,
        supportedActions: allActionNames
    )

    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}
