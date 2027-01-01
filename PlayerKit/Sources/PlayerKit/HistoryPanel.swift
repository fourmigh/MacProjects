import SwiftUI
import LayoutKit

/// 观看历史面板：只负责显示，数据与动作由宿主提供。
/// 布局复用详情页的卡片与选集进度样式（WatchProgressCard），宽度限制在 1040 居中，避免行内大块留白。
@MainActor
public struct HistoryPanel: View {
    public let entries: [HistoryEntry]
    public let onOpen: (HistoryEntry) -> Void
    public let onPlayInternal: (HistoryEntry) -> Void
    public let onOpenEpisode: (HistoryEntry, String) -> Void
    public let onDownloadEpisode: (HistoryEntry, String) -> Void
    public let onPauseDownload: (HistoryEntry, String) -> Void
    public let onResumeDownload: (HistoryEntry, String) -> Void
    public let onRemoveDownload: (HistoryEntry, String) -> Void
    public let onRemove: (HistoryEntry) -> Void
    public let onClear: () -> Void
    public let onCopyLink: (HistoryEntry) -> Void

    @ObservedObject private var downloads = VideoDownloadManager.shared
    @ObservedObject private var model = HistoryPanelModel()
    @ObservedObject private var layout = LayoutMetrics.shared

    public init(
        entries: [HistoryEntry],
        onOpen: @escaping (HistoryEntry) -> Void,
        onPlayInternal: @escaping (HistoryEntry) -> Void,
        onOpenEpisode: @escaping (HistoryEntry, String) -> Void,
        onDownloadEpisode: @escaping (HistoryEntry, String) -> Void,
        onPauseDownload: @escaping (HistoryEntry, String) -> Void,
        onResumeDownload: @escaping (HistoryEntry, String) -> Void,
        onRemoveDownload: @escaping (HistoryEntry, String) -> Void,
        onRemove: @escaping (HistoryEntry) -> Void,
        onClear: @escaping () -> Void,
        onCopyLink: @escaping (HistoryEntry) -> Void
    ) {
        self.entries = entries
        self.onOpen = onOpen
        self.onPlayInternal = onPlayInternal
        self.onOpenEpisode = onOpenEpisode
        self.onDownloadEpisode = onDownloadEpisode
        self.onPauseDownload = onPauseDownload
        self.onResumeDownload = onResumeDownload
        self.onRemoveDownload = onRemoveDownload
        self.onRemove = onRemove
        self.onClear = onClear
        self.onCopyLink = onCopyLink
    }

    private var cardBackground: Color {
        Color(red: 0.075, green: 0.075, blue: 0.10)
    }

    /// 历史卡片整体比详情页选集略大一点，但保持紧凑密度。
    private let cardScale: CGFloat = 1.12

    public var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: layout.spacing(14)) {
                    header
                    if entries.isEmpty {
                        emptyState
                    } else {
                        ForEach(entries) { entry in
                            entryCard(entry)
                        }
                    }
                }
                .frame(maxWidth: layout.size(1040), alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, layout.padding(18))
                .padding(.top, layout.padding(12))
                .padding(.bottom, layout.padding(22))
            }
            dialogs
        }
        .animation(.easeInOut(duration: 0.15), value: model.pendingClear)
        .animation(.easeInOut(duration: 0.15), value: model.pendingRemove?.key)
        .animation(.easeInOut(duration: 0.15), value: model.pendingRemoveDownload?.1)
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: layout.spacing(10)) {
            Text(PlayerStrings.historyTitle)
                .font(.system(size: layout.font(.title3), weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if !entries.isEmpty {
                Text(PlayerStrings.historyCount(entries.count))
                    .font(.system(size: layout.font(.caption)))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 0)
            if !entries.isEmpty {
                Button {
                    model.pendingClear = true
                } label: {
                    Text(PlayerStrings.historyClear)
                        .font(.system(size: layout.font(.headline), weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, layout.padding(20))
                        .frame(minHeight: layout.bottomBarHeight)
                        .background(
                            Color.red.opacity(0.62),
                            in: RoundedRectangle(cornerRadius: layout.radius(10))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: layout.radius(10)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: layout.spacing(12)) {
            Image(systemName: "clock")
                .font(.system(size: layout.size(36)))
                .foregroundStyle(.secondary)
            Text(PlayerStrings.historyEmpty)
                .font(.system(size: layout.font(.body), weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, layout.padding(100))
    }

    @ViewBuilder
    private var dialogs: some View {
        if model.pendingClear {
            PlayerConfirmDialog(
                title: PlayerStrings.historyClearConfirm,
                confirmTitle: PlayerStrings.historyConfirm,
                cancelTitle: PlayerStrings.historyCancel,
                onConfirm: {
                    model.pendingClear = false
                    onClear()
                },
                onCancel: { model.pendingClear = false }
            )
        }
        if let entry = model.pendingRemove {
            PlayerConfirmDialog(
                title: PlayerStrings.historyDeleteConfirm,
                confirmTitle: PlayerStrings.historyDelete,
                cancelTitle: PlayerStrings.historyCancel,
                onConfirm: {
                    model.pendingRemove = nil
                    onRemove(entry)
                },
                onCancel: { model.pendingRemove = nil }
            )
        }
        if let item = model.pendingRemoveDownload {
            PlayerConfirmDialog(
                title: PlayerStrings.historyRemoveDownload,
                confirmTitle: PlayerStrings.historyDelete,
                cancelTitle: PlayerStrings.historyCancel,
                onConfirm: {
                    model.pendingRemoveDownload = nil
                    onRemoveDownload(item.0, item.1)
                },
                onCancel: { model.pendingRemoveDownload = nil }
            )
        }
    }

    // MARK: - 历史条目卡片

    private func entryCard(_ entry: HistoryEntry) -> some View {
        let hasEpisodes = !entry.episodes.isEmpty
        return VStack(alignment: .leading, spacing: layout.spacing(10)) {
            HStack(alignment: .center, spacing: layout.spacing(8)) {
                Text(entry.title)
                    .font(.system(size: layout.font(.title3), weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                if entry.seriesId > 0, !entry.seriesName.isEmpty {
                    Text(entry.seriesName)
                        .font(.system(size: layout.font(.caption2), weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .padding(.horizontal, layout.padding(7))
                        .padding(.vertical, layout.padding(2))
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
                Spacer(minLength: 0)
                iconButton("ellipsis") {
                    model.menuEntryKey = entry.key
                }
                .popover(isPresented: Binding(
                    get: { model.menuEntryKey == entry.key },
                    set: { if !$0 && model.menuEntryKey == entry.key { model.menuEntryKey = nil } }
                ), arrowEdge: .trailing) {
                    VStack(alignment: .leading, spacing: 0) {
                        menuRow(PlayerStrings.historyPlayInternal, color: .primary) {
                            model.menuEntryKey = nil
                            onPlayInternal(entry)
                        }
                        menuRow(PlayerStrings.historyCopyLink, color: .primary) {
                            model.menuEntryKey = nil
                            onCopyLink(entry)
                        }
                        Divider()
                        menuRow(PlayerStrings.historyDelete, color: .red) {
                            model.menuEntryKey = nil
                            model.pendingRemove = entry
                        }
                    }
                    .padding(.vertical, 6)
                    .frame(minWidth: 160)
                }
            }

            if hasEpisodes {
                WatchFlowLayout(spacing: layout.spacing(8), minItemWidth: layout.size(168)) {
                    ForEach(sortedEpisodes(entry), id: \.key) { item in
                        episodeCard(entry, key: item.key, episode: item.value)
                    }
                }
            } else {
                legacyCard(entry)
            }
        }
        .padding(layout.padding(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: layout.radius(14))
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: layout.radius(14))
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
    }

    private func legacyCard(_ entry: HistoryEntry) -> some View {
        let name = entry.episodeName.isEmpty ? entry.title : entry.episodeName
        return WatchProgressCard(
            title: name,
            positionMs: entry.positionMs,
            durationMs: entry.durationMs,
            isHighlighted: true,
            scale: cardScale,
            onTap: { onOpen(entry) }
        )
        .contextMenu {
            Button(PlayerStrings.historyPlayInternal) { onPlayInternal(entry) }
            Button(PlayerStrings.historyCopyLink) { onCopyLink(entry) }
            Divider()
            Button(PlayerStrings.historyDelete, role: .destructive) { model.pendingRemove = entry }
        }
    }

    private func episodeCard(_ entry: HistoryEntry, key: String, episode: EpisodeProgress) -> some View {
        let name = episode.episodeName.isEmpty ? key : episode.episodeName
        let isLast = key == entry.episodeKey
        let status = statusInfo(episode)
        let inlineStatus: String
        if isLast {
            inlineStatus = status.text
        } else {
            inlineStatus = episode.sourceInvalid ? PlayerStrings.historyInvalidSource : ""
        }
        return WatchProgressCard(
            title: name,
            positionMs: episode.positionMs,
            durationMs: episode.durationMs,
            isHighlighted: isLast,
            statusText: inlineStatus,
            statusColor: status.color,
            downloadFraction: downloadFraction(episode),
            scale: cardScale,
            fillsWidth: false,
            download: downloadAction(entry, key: key, episode: episode),
            onTap: { onOpenEpisode(entry, key) }
        )
        .contextMenu {
            Button(PlayerStrings.historyDownload) { onDownloadEpisode(entry, key) }
            if !episode.videoUrl.isEmpty {
                Button(PlayerStrings.historyRemoveDownload, role: .destructive) {
                    model.pendingRemoveDownload = (entry, key)
                }
            }
        }
    }

    // MARK: - 控件

    private func iconButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: layout.iconSize() * 1.15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: layout.controlHeight() * 1.15, height: layout.controlHeight() * 1.15)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: layout.radius(8)))
                .contentShape(RoundedRectangle(cornerRadius: layout.radius(8)))
        }
        .buttonStyle(.plain)
    }

    private func menuRow(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: layout.font(.body)))
                .foregroundStyle(color)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 辅助

    private func downloadAction(_ entry: HistoryEntry, key: String, episode: EpisodeProgress) -> WatchDownloadAction? {
        guard !episode.videoUrl.isEmpty else { return nil }
        switch downloads.status(for: episode.videoUrl) {
        case .completed:
            return WatchDownloadAction(symbol: "checkmark.circle.fill", color: .green,
                                       help: PlayerStrings.historyDownloaded) {
                model.pendingRemoveDownload = (entry, key)
            }
        case .downloading, .preparing:
            return WatchDownloadAction(symbol: "pause.circle", color: .white.opacity(0.85),
                                       help: PlayerStrings.historyPause) {
                onPauseDownload(entry, key)
            }
        case .paused:
            return WatchDownloadAction(symbol: "arrow.down.circle", color: .white.opacity(0.85),
                                       help: PlayerStrings.historyResume) {
                onResumeDownload(entry, key)
            }
        case .failed:
            return WatchDownloadAction(symbol: "arrow.clockwise.circle", color: .orange,
                                       help: PlayerStrings.historyFailed) {
                onDownloadEpisode(entry, key)
            }
        default:
            return WatchDownloadAction(symbol: "arrow.down.circle", color: .white.opacity(0.85),
                                       help: PlayerStrings.historyDownload) {
                onDownloadEpisode(entry, key)
            }
        }
    }

    private func statusInfo(_ episode: EpisodeProgress) -> (text: String, color: Color) {
        var parts: [String] = []
        if episode.sourceInvalid { parts.append(PlayerStrings.historyInvalidSource) }
        let status = downloads.status(for: episode.videoUrl)
        let label = statusLabel(status)
        if !label.isEmpty { parts.append(label) }
        let color: Color
        if episode.sourceInvalid {
            color = .orange
        } else {
            switch status {
            case .completed: color = .green
            case .failed: color = .orange
            default: color = .white.opacity(0.6)
            }
        }
        return (parts.joined(separator: " · "), color)
    }

    private func sortedEpisodes(_ entry: HistoryEntry) -> [(key: String, value: EpisodeProgress)] {
        if entry.seriesId > 0 && entry.key.hasPrefix("series:") {
            return entry.episodes.sorted { $0.value.order < $1.value.order }.map { ($0.key, $0.value) }
        }
        return entry.episodes.sorted { lhs, rhs in
            episodeOrder(lhs.key, lhs.value) < episodeOrder(rhs.key, rhs.value)
        }.map { ($0.key, $0.value) }
    }

    private func episodeOrder(_ key: String, _ episode: EpisodeProgress) -> Int64 {
        if let range = episode.episodeName.range(of: "\\d+", options: .regularExpression),
           let number = Int64(episode.episodeName[range]) {
            return number
        }
        return Int64(key) ?? Int64.max
    }

    private func downloadFraction(_ episode: EpisodeProgress) -> Float {
        guard !episode.videoUrl.isEmpty else { return 0 }
        switch downloads.status(for: episode.videoUrl) {
        case .completed: return 1
        case .downloading(let percent, _): return percent
        default: return 0
        }
    }

    private func statusLabel(_ status: DownloadStatus) -> String {
        switch status {
        case .completed: return PlayerStrings.historyDownloaded
        case .downloading, .preparing: return PlayerStrings.historyDownloading
        case .paused: return PlayerStrings.historyPaused
        case .failed: return PlayerStrings.historyFailed
        default: return ""
        }
    }
}

@MainActor
final class HistoryPanelModel: ObservableObject {
    @Published var pendingRemove: HistoryEntry?
    @Published var pendingClear = false
    @Published var pendingRemoveDownload: (HistoryEntry, String)?
    @Published var menuEntryKey: String?
}
