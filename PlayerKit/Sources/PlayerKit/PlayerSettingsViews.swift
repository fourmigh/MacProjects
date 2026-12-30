import SwiftUI
import LayoutKit

/// 播放器设置通用卡片容器（与 WebFilm 的设置卡片风格一致，可被任意宿主复用）。
public struct PlayerSettingsCard<Content: View>: View {
    let content: () -> Content
    @ObservedObject private var layout = LayoutMetrics.shared

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: layout.spacing(8)) {
            content()
        }
        .padding(layout.padding(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: layout.radius(10)))
        .overlay(RoundedRectangle(cornerRadius: layout.radius(10)).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

/// 播放器设置（仅内置播放器）+ Wi-Fi 自动下载。
public struct PlayerDefaultSettingView: View {
    @ObservedObject private var prefs = PlayerPreferences.shared
    @ObservedObject private var layout = LayoutMetrics.shared

    public init() {}

    public var body: some View {
        PlayerSettingsCard {
            Text(PlayerStrings.playerSettingsTitle)
                .layoutFont(.headline)
            Text(PlayerStrings.playerSettingsDesc)
                .layoutFont(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: Binding(
                get: { prefs.autoDownloadOnWifi },
                set: { prefs.autoDownloadOnWifi = $0 }
            )) {
                VStack(alignment: .leading, spacing: layout.spacing(2)) {
                    Text(PlayerStrings.autoDownloadTitle)
                        .layoutFont(.body)
                    Text(PlayerStrings.autoDownloadDesc)
                        .layoutFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
        }
    }
}

/// 播放器手势开关：左半边亮度、右半边音量。
public struct PlayerGestureSettingView: View {
    @ObservedObject private var prefs = PlayerPreferences.shared
    @ObservedObject private var layout = LayoutMetrics.shared

    public init() {}

    public var body: some View {
        PlayerSettingsCard {
            Text(PlayerStrings.gestureSettingsTitle)
                .layoutFont(.headline)
            Text(PlayerStrings.gestureSettingsDesc)
                .layoutFont(.caption)
                .foregroundStyle(.secondary)
            Toggle(isOn: Binding(
                get: { prefs.gestureBrightnessEnabled },
                set: { prefs.gestureBrightnessEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureBrightnessSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureVolumeEnabled },
                set: { prefs.gestureVolumeEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureVolumeSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureSeekEnabled },
                set: { prefs.gestureSeekEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureSeekSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureDoubleTapEnabled },
                set: { prefs.gestureDoubleTapEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureDoubleTapSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gesturePinchFullScreenEnabled },
                set: { prefs.gesturePinchFullScreenEnabled = $0 }
            )) {
                Text(PlayerStrings.gesturePinchSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureMinimizeWindowEnabled },
                set: { prefs.gestureMinimizeWindowEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureMinimizeSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureCloseWindowEnabled },
                set: { prefs.gestureCloseWindowEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureCloseSetting)
                    .layoutFont(.body)
            }
            .toggleStyle(.switch)
        }
    }
}

/// 主题强调色设置。
public struct PlayerAccentSettingView: View {
    @ObservedObject private var prefs = PlayerPreferences.shared
    @ObservedObject private var layout = LayoutMetrics.shared

    private static let options: [(key: String, fallback: String, argb: UInt32)] = [
        ("accent.blue", "蓝色", 0xFF5B8DEF),
        ("accent.purple", "紫色", 0xFF9B6BFF),
        ("accent.green", "绿色", 0xFF34C759),
        ("accent.orange", "橙色", 0xFFFF9F0A),
        ("accent.pink", "粉色", 0xFFFF6B9A),
        ("accent.red", "红色", 0xFFFF453A),
        ("accent.teal", "青色", 0xFF30D5C8),
    ]

    public init() {}

    public var body: some View {
        PlayerSettingsCard {
            Text(PlayerStrings.accentTitle)
                .layoutFont(.headline)
            Text(PlayerStrings.accentDesc)
                .layoutFont(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: layout.spacing(12)) {
                ForEach(Array(Self.options.enumerated()), id: \.offset) { _, option in
                    Button {
                        prefs.accentColor = option.argb
                    } label: {
                        Circle()
                            .fill(Color(argb: option.argb))
                            .frame(width: layout.size(24), height: layout.size(24))
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: prefs.accentColor == option.argb ? 2.5 : 0)
                                    .padding(-layout.size(4))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(PlayerStrings.t(option.key, option.fallback))
                }
            }
            .padding(.vertical, layout.padding(4))
        }
    }
}
