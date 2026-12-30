import Foundation
import SwiftUI

/// 播放器相关设置，保存在 UserDefaults。
public final class PlayerPreferences: ObservableObject {
    public static let shared = PlayerPreferences()

    private let defaults: UserDefaults

    private enum Key {
        static let autoDownloadOnWifi = "player.autoDownloadOnWifi"
        static let downloadOnMobileData = "player.downloadOnMobileData"
        static let accent = "player.accent"
        static let titleAlpha = "player.titleAlpha"
        static let volume = "player.volume"
        static let brightness = "player.brightness"
        static let gestureBrightness = "player.gestureBrightness"
        static let gestureVolume = "player.gestureVolume"
        static let gestureSeek = "player.gestureSeek"
        static let gestureDoubleTap = "player.gestureDoubleTap"
        static let gesturePinchFullScreen = "player.gesturePinchFullScreen"
        static let gestureMinimizeWindow = "player.gestureMinimizeWindow"
        static let gestureCloseWindow = "player.gestureCloseWindow"
    }

    public static let defaultAccent: UInt32 = 0xFF5B8DEF

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var autoDownloadOnWifi: Bool {
        get {
            if defaults.object(forKey: Key.autoDownloadOnWifi) == nil { return true }
            return defaults.bool(forKey: Key.autoDownloadOnWifi)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.autoDownloadOnWifi)
        }
    }

    public var downloadOnMobileData: Bool {
        get { defaults.bool(forKey: Key.downloadOnMobileData) }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.downloadOnMobileData)
        }
    }

    /// 强调色，0xAARRGGBB。
    public var accentColor: UInt32 {
        get {
            if let value = defaults.object(forKey: Key.accent) as? NSNumber {
                return value.uint32Value
            }
            return Self.defaultAccent
        }
        set {
            objectWillChange.send()
            defaults.set(NSNumber(value: newValue), forKey: Key.accent)
        }
    }

    /// 播放器音量，0 ~ 1，默认 0.7（首次使用不会直接 100% 太响）。
    public var volume: Float {
        get {
            if defaults.object(forKey: Key.volume) == nil { return 0.7 }
            return min(max(Float(defaults.double(forKey: Key.volume)), 0), 1)
        }
        set {
            objectWillChange.send()
            defaults.set(Double(min(max(newValue, 0), 1)), forKey: Key.volume)
        }
    }

    /// 播放画面亮度（遮罩调节），0 ~ 1，默认 1（不遮罩）。
    public var brightness: Float {
        get {
            if defaults.object(forKey: Key.brightness) == nil { return 1.0 }
            return min(max(Float(defaults.double(forKey: Key.brightness)), 0), 1)
        }
        set {
            objectWillChange.send()
            defaults.set(Double(min(max(newValue, 0), 1)), forKey: Key.brightness)
        }
    }

    /// 触控板手势：左半边上下滑调画面亮度。
    public var gestureBrightnessEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gestureBrightness) == nil { return true }
            return defaults.bool(forKey: Key.gestureBrightness)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gestureBrightness)
        }
    }

    /// 触控板手势：右半边上下滑调播放器音量。
    public var gestureVolumeEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gestureVolume) == nil { return true }
            return defaults.bool(forKey: Key.gestureVolume)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gestureVolume)
        }
    }

    /// 触控板手势：左右滑快进/快退。
    public var gestureSeekEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gestureSeek) == nil { return true }
            return defaults.bool(forKey: Key.gestureSeek)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gestureSeek)
        }
    }

    /// 触控板双击暂停/播放。
    public var gestureDoubleTapEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gestureDoubleTap) == nil { return true }
            return defaults.bool(forKey: Key.gestureDoubleTap)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gestureDoubleTap)
        }
    }

    /// 触控板双指张开/捏合切换全屏。
    public var gesturePinchFullScreenEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gesturePinchFullScreen) == nil { return true }
            return defaults.bool(forKey: Key.gesturePinchFullScreen)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gesturePinchFullScreen)
        }
    }

    /// 三指下滑最小化窗口。
    public var gestureMinimizeWindowEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gestureMinimizeWindow) == nil { return true }
            return defaults.bool(forKey: Key.gestureMinimizeWindow)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gestureMinimizeWindow)
        }
    }

    /// 三指上滑关闭窗口。
    public var gestureCloseWindowEnabled: Bool {
        get {
            if defaults.object(forKey: Key.gestureCloseWindow) == nil { return true }
            return defaults.bool(forKey: Key.gestureCloseWindow)
        }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Key.gestureCloseWindow)
        }
    }

    /// 播放器标题栏背景透明度，0 ~ 1。
    public var titleAlpha: Float {
        get {
            if defaults.object(forKey: Key.titleAlpha) == nil { return 0.82 }
            return Float(defaults.double(forKey: Key.titleAlpha))
        }
        set {
            objectWillChange.send()
            defaults.set(Double(newValue), forKey: Key.titleAlpha)
        }
    }
}

public extension Color {
    init(argb: UInt32) {
        let a = Double((argb >> 24) & 0xFF) / 255.0
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}
