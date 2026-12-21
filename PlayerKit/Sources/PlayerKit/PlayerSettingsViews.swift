import SwiftUI

/// 播放器设置通用卡片容器（与 WebFilm 的设置卡片风格一致，可被任意宿主复用）。
public struct PlayerSettingsCard<Content: View>: View {
    let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

/// 默认播放器 + Wi-Fi 自动下载设置。
public struct PlayerDefaultSettingView: View {
    @ObservedObject private var prefs = PlayerPreferences.shared
    private let onPlayerChanged: (() -> Void)?

    public init(onPlayerChanged: (() -> Void)? = nil) {
        self.onPlayerChanged = onPlayerChanged
    }

    public var body: some View {
        PlayerSettingsCard {
            Text(PlayerStrings.playerSettingsTitle)
                .font(.headline)
            Text(PlayerStrings.playerSettingsDesc)
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("", selection: Binding(
                get: { prefs.defaultPlayer },
                set: { value in
                    prefs.defaultPlayer = value
                    onPlayerChanged?()
                }
            )) {
                Text(PlayerStrings.playerWeb).tag(PlayerType.web)
                Text(PlayerStrings.playerInternal).tag(PlayerType.media3)
                Text(PlayerStrings.playerExternal).tag(PlayerType.external)
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            Toggle(isOn: Binding(
                get: { prefs.autoDownloadOnWifi },
                set: { prefs.autoDownloadOnWifi = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(PlayerStrings.autoDownloadTitle)
                    Text(PlayerStrings.autoDownloadDesc)
                        .font(.caption)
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

    public init() {}

    public var body: some View {
        PlayerSettingsCard {
            Text(PlayerStrings.gestureSettingsTitle)
                .font(.headline)
            Text(PlayerStrings.gestureSettingsDesc)
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(isOn: Binding(
                get: { prefs.gestureBrightnessEnabled },
                set: { prefs.gestureBrightnessEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureBrightnessSetting)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureVolumeEnabled },
                set: { prefs.gestureVolumeEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureVolumeSetting)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureSeekEnabled },
                set: { prefs.gestureSeekEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureSeekSetting)
            }
            .toggleStyle(.switch)
            Toggle(isOn: Binding(
                get: { prefs.gestureDoubleTapEnabled },
                set: { prefs.gestureDoubleTapEnabled = $0 }
            )) {
                Text(PlayerStrings.gestureDoubleTapSetting)
            }
            .toggleStyle(.switch)
        }
    }
}

/// 主题强调色设置。
public struct PlayerAccentSettingView: View {
    @ObservedObject private var prefs = PlayerPreferences.shared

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
                .font(.headline)
            Text(PlayerStrings.accentDesc)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(Array(Self.options.enumerated()), id: \.offset) { _, option in
                    Button {
                        prefs.accentColor = option.argb
                    } label: {
                        Circle()
                            .fill(Color(argb: option.argb))
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .stroke(Color.white, lineWidth: prefs.accentColor == option.argb ? 2.5 : 0)
                                    .padding(-4)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(PlayerStrings.t(option.key, option.fallback))
                }
            }
            .padding(.vertical, 4)
        }
    }
}
