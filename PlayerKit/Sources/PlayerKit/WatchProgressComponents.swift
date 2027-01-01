import SwiftUI
import LayoutKit

/// 观看进度文字：详情页选集与观看历史共用。
public func watchProgressText(positionMs: Int64, durationMs: Int64) -> String {
    let position = formatDuration(positionMs)
    if durationMs > 0 {
        if positionMs >= durationMs - 30_000 {
            return String(format: PlayerStrings.t("detail.watched", "已看完 · %1$@"), position)
        }
        return String(format: PlayerStrings.t("detail.progressDetail", "看到 %1$@ / %2$@"),
                      position, formatDuration(durationMs))
    }
    return String(format: PlayerStrings.t("detail.progressPosition", "看到 %1$@"), position)
}

/// 观看进度条：实色为观看进度，浅色为下载进度。
public struct WatchProgressBar: View {
    public let watch: Float
    public let download: Float

    public init(watch: Float, download: Float = 0) {
        self.watch = watch
        self.download = download
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(Color.accentColor.opacity(0.35))
                    .frame(width: geo.size.width * CGFloat(min(max(download, 0), 1)))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: geo.size.width * CGFloat(min(max(watch, 0), 1)))
            }
        }
    }
}

/// 选集 / 历史条目上的下载状态按钮描述。
public struct WatchDownloadAction {
    public let symbol: String
    public let color: Color
    public let help: String
    public let action: () -> Void

    public init(symbol: String, color: Color, help: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.color = color
        self.help = help
        self.action = action
    }
}

/// 观看进度卡片按钮：详情页选集和观看历史共用的核心样式。
/// 左侧为集名 + 进度条 + 进度文字，右侧可选下载按钮；上次观看使用主题色实心背景。
@MainActor
public struct WatchProgressCard: View {
    public let title: String
    public let positionMs: Int64
    public let durationMs: Int64
    public let isHighlighted: Bool
    public let symbol: String?
    public let statusText: String
    public let statusColor: Color
    public let downloadFraction: Float
    public let scale: CGFloat
    /// 为 false 时卡片宽度由内容决定（流式布局使用），不再撑满可用宽度。
    public let fillsWidth: Bool
    public let download: WatchDownloadAction?
    public let onTap: () -> Void

    @ObservedObject private var layout = LayoutMetrics.shared

    public init(
        title: String,
        positionMs: Int64,
        durationMs: Int64 = 0,
        isHighlighted: Bool = false,
        symbol: String? = nil,
        statusText: String = "",
        statusColor: Color = Color.white.opacity(0.6),
        downloadFraction: Float = 0,
        scale: CGFloat = 1,
        fillsWidth: Bool = true,
        download: WatchDownloadAction? = nil,
        onTap: @escaping () -> Void
    ) {
        self.title = title
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.isHighlighted = isHighlighted
        self.symbol = symbol
        self.statusText = statusText
        self.statusColor = statusColor
        self.downloadFraction = downloadFraction
        self.scale = scale
        self.fillsWidth = fillsWidth
        self.download = download
        self.onTap = onTap
    }

    private var hasProgress: Bool {
        positionMs > 0 || durationMs > 0
    }

    private var completed: Bool {
        hasProgress && durationMs > 0 && positionMs >= durationMs - 30_000
    }

    private var fraction: CGFloat {
        guard durationMs > 0 else { return 0 }
        return min(max(CGFloat(positionMs) / CGFloat(durationMs), 0), 1)
    }

    private var resolvedSymbol: String {
        if let symbol { return symbol }
        if completed { return "checkmark.circle.fill" }
        return isHighlighted ? "play.circle.fill" : "play.circle"
    }

    public var body: some View {
        let s = scale
        let accent = Color(argb: PlayerPreferences.shared.accentColor)
        HStack(alignment: .center, spacing: layout.spacing(4)) {
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: layout.spacing(4) * s) {
                    HStack(spacing: layout.spacing(6) * s) {
                        Image(systemName: resolvedSymbol)
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        if !statusText.isEmpty {
                            Text(statusText)
                                .font(.system(size: layout.font(.caption2) * s))
                                .foregroundStyle(isHighlighted ? Color.white.opacity(0.9) : statusColor)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: layout.font(.callout) * s, weight: .medium))
                    .foregroundStyle(.white)

                    if hasProgress {
                        progressBar(track: isHighlighted ? 0.28 : 0.12,
                                    fill: completed ? (isHighlighted ? Color.white : Color.green.opacity(0.8))
                                                    : (isHighlighted ? Color.white : accent),
                                    height: max(3, layout.size(4) * s))
                        Text(watchProgressText(positionMs: positionMs, durationMs: durationMs))
                            .font(.system(size: layout.font(.caption2) * s))
                            .foregroundStyle(.white.opacity(isHighlighted ? 0.9 : 0.62))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, layout.padding(10) * s)
                .padding(.vertical, layout.padding(7) * s)
                .frame(minHeight: layout.bottomBarHeight * s, alignment: .leading)
                .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                .background(
                    isHighlighted ? accent : Color.clear,
                    in: RoundedRectangle(cornerRadius: layout.radius(8))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: layout.radius(8))
                        .stroke(Color.white.opacity(isHighlighted ? 0.0 : 0.09), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: layout.radius(8)))
            }
            .buttonStyle(.plain)

            if let download {
                Button(action: download.action) {
                    Image(systemName: download.symbol)
                        .font(.system(size: layout.iconSize() * s))
                        .foregroundStyle(download.color)
                        .frame(width: layout.controlHeight() * s, height: layout.controlHeight() * s)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                        .contentShape(RoundedRectangle(cornerRadius: layout.radius(8)))
                }
                .buttonStyle(.plain)
                .help(download.help)
            }
        }
    }

    private func progressBar(track: Double, fill: Color, height: CGFloat) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(track))
                if downloadFraction > 0 {
                    Capsule()
                        .fill(fill.opacity(0.35))
                        .frame(width: geo.size.width * CGFloat(min(max(downloadFraction, 0), 1)))
                }
                Capsule()
                    .fill(fill)
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: height)
    }
}
