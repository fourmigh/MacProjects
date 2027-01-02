import Foundation

/// 手机无线触摸板通过 LanLink `touchpad/control` 路由发来的动作。
/// 与 Android 端 `org.caojun.touchpad.core.TouchpadAction` 一一对应。
public enum TouchpadAction: Equatable, Sendable {
    case brightnessDelta(Float)
    case volumeDelta(Float)
    case seekBegin
    case seekMove(ratio: Float)
    case seekEnd(commit: Bool)
    case playPause
    case fullScreen(enter: Bool)
    case minimizeWindow
    case closeWindow
    case mouseMove(dx: Float, dy: Float)
    case leftClick
    case rightClick
    case mouseScroll(deltaX: Float, deltaY: Float)
}

public enum TouchpadProtocolError: Error, Equatable, LocalizedError {
    case frameTooShort(Int)
    case unsupportedVersion(UInt8)
    case unknownAction(UInt8)
    case invalidLength(expected: Int, actual: Int)
    case invalidBool(UInt8)

    public var errorDescription: String? {
        switch self {
        case .frameTooShort(let count):
            return "触摸板协议帧过短：\(count) 字节"
        case .unsupportedVersion(let version):
            return "不支持的触摸板协议版本：\(version)"
        case .unknownAction(let type):
            return "未知的触摸板动作类型：0x\(String(type, radix: 16))"
        case .invalidLength(let expected, let actual):
            return "触摸板协议帧长度不正确：期望 \(expected) 字节，实际 \(actual) 字节"
        case .invalidBool(let value):
            return "非法的布尔参数：\(value)"
        }
    }
}

/// 触摸板业务协议解码器，与 Android `TouchpadCodec` 线协议逐字节一致：
/// ```
/// byte 0: 协议版本（当前 1）
/// byte 1: 动作类型
/// 之后:   参数（大端 float32 / bool 单字节），无参数动作到此结束
/// ```
public enum TouchpadProtocol {
    public static let route = "touchpad/control"
    public static let configRoute = "touchpad/config"
    public static let version: UInt8 = 1

    private static let typeBrightnessDelta: UInt8 = 0x01
    private static let typeVolumeDelta: UInt8 = 0x02
    private static let typeSeekBegin: UInt8 = 0x03
    private static let typeSeekMove: UInt8 = 0x04
    private static let typeSeekEnd: UInt8 = 0x05
    private static let typePlayPause: UInt8 = 0x06
    private static let typeFullScreen: UInt8 = 0x07
    private static let typeMinimizeWindow: UInt8 = 0x08
    private static let typeCloseWindow: UInt8 = 0x09
    private static let typeMouseMove: UInt8 = 0x0A
    private static let typeLeftClick: UInt8 = 0x0B
    private static let typeRightClick: UInt8 = 0x0C
    private static let typeMouseScroll: UInt8 = 0x0D

    public static func decode(_ bytes: Data) throws -> TouchpadAction {
        let frame = [UInt8](bytes)
        guard frame.count >= 2 else {
            throw TouchpadProtocolError.frameTooShort(frame.count)
        }
        guard frame[0] == version else {
            throw TouchpadProtocolError.unsupportedVersion(frame[0])
        }
        let type = frame[1]
        switch type {
        case typeBrightnessDelta:
            try requireLength(frame, 6)
            return .brightnessDelta(readFloat(frame, at: 2))
        case typeVolumeDelta:
            try requireLength(frame, 6)
            return .volumeDelta(readFloat(frame, at: 2))
        case typeSeekBegin:
            try requireLength(frame, 2)
            return .seekBegin
        case typeSeekMove:
            try requireLength(frame, 6)
            return .seekMove(ratio: readFloat(frame, at: 2))
        case typeSeekEnd:
            try requireLength(frame, 3)
            return .seekEnd(commit: try readBool(frame))
        case typePlayPause:
            try requireLength(frame, 2)
            return .playPause
        case typeFullScreen:
            try requireLength(frame, 3)
            return .fullScreen(enter: try readBool(frame))
        case typeMinimizeWindow:
            try requireLength(frame, 2)
            return .minimizeWindow
        case typeCloseWindow:
            try requireLength(frame, 2)
            return .closeWindow
        case typeMouseMove:
            try requireLength(frame, 10)
            return .mouseMove(
                dx: readFloat(frame, at: 2),
                dy: readFloat(frame, at: 6)
            )
        case typeLeftClick:
            try requireLength(frame, 2)
            return .leftClick
        case typeRightClick:
            try requireLength(frame, 2)
            return .rightClick
        case typeMouseScroll:
            try requireLength(frame, 10)
            return .mouseScroll(
                deltaX: readFloat(frame, at: 2),
                deltaY: readFloat(frame, at: 6)
            )
        default:
            throw TouchpadProtocolError.unknownAction(type)
        }
    }

    private static func requireLength(_ frame: [UInt8], _ expected: Int) throws {
        guard frame.count == expected else {
            throw TouchpadProtocolError.invalidLength(expected: expected, actual: frame.count)
        }
    }

    private static func readFloat(_ frame: [UInt8], at offset: Int) -> Float {
        let bits = UInt32(frame[offset]) << 24
            | UInt32(frame[offset + 1]) << 16
            | UInt32(frame[offset + 2]) << 8
            | UInt32(frame[offset + 3])
        return Float(bitPattern: bits)
    }

    private static func readBool(_ frame: [UInt8]) throws -> Bool {
        switch frame[2] {
        case 0:
            return false
        case 1:
            return true
        default:
            throw TouchpadProtocolError.invalidBool(frame[2])
        }
    }
}
