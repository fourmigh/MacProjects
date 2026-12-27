import SwiftUI
import LayoutKit

/// 观看历史面板：只负责显示，数据与动作由宿主提供。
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
    public let onPlayExternal: (HistoryEntry) -> Void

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
        onCopyLink: @escaping (HistoryEntry) -> Void,
        onPlayExternal: @escaping (HistoryEntry) -> Void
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
        self.onPlayExternal = onPlayExternal
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(PlayerStrings.historyTitle)
                    .font(.system(size: layout.font(.title3), weight: .bold))
                Spacer()
                if !entries.isEmpty {
                    Button(PlayerStrings.historyClear) {
                        model.pendingClear = true
                    }
                    .buttonStyle(.link)
                }
            }
            .padding(.horizontal, layout.padding(16))
            .padding(.vertical, layout.padding(12))
            Divider()
            if entries.isEmpty {
                VStack(spacing: layout.spacing(10)) {
                    Image(systemName: "clock")
                        .font(.system(size: layout.size(36)))
                        .foregroundStyle(.secondary)
                    Text(PlayerStrings.historyEmpty)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            entryRow(entry)
                            if model.expanded.contains(entry.key) {
                                episodeList(entry)
                            }
                            Divider()
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            PlayerStrings.historyClearConfirm,
            isPresented: $model.pendingClear,
            titleVisibility: .visible
        ) {
            Button(PlayerStrings.historyConfirm, role: .destructive) { onClear() }
            Button(PlayerStrings.historyCancel, role: .cancel) {}
        }
        .confirmationDialog(
            PlayerStrings.historyDeleteConfirm,
            isPresented: Binding(
                get: { model.pendingRemove != nil },
                set: { if !$0 { model.pendingRemove = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(PlayerStrings.historyDelete, role: .destructive) {
                if let entry = model.pendingRemove { onRemove(entry) }
                model.pendingRemove = nil
            }
            Button(PlayerStrings.historyCancel, role: .cancel) { model.pendingRemove = nil }
        }
        .confirmationDialog(
            PlayerStrings.historyRemoveDownload,
            isPresented: Binding(
                get: { model.pendingRemoveDownload != nil },
                set: { if !$0 { model.pendingRemoveDownload = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(PlayerStrings.historyDelete, role: .destructive) {
                if let item = model.pendingRemoveDownload {
                    onRemoveDownload(item.0, item.1)
                }
                model.pendingRemoveDownload = nil
            }
            Button(PlayerStrings.historyCancel, role: .cancel) { model.pendingRemoveDownload = nil }
        }
    }

    // MARK: - 条目行

    @ViewBuilder
    private func entryRow(_ entry: HistoryEntry) -> some View {
        let episodeCount = entry.episodes.count
        HStack(alignment: .top, spacing: layout.spacing(10)) {
            Button {
                onOpen(entry)
            } label: {
                VStack(alignment: .leading, spacing: layout.spacing(5)) {
                    HStack(spacing: layout.spacing(6)) {
                        Text(entry.title)
                            .font(.system(size: layout.font(.body), weight: .medium))
                            .lineLimit(1)
                        if entry.seriesId > 0 {
                            Text(entry.seriesName)
                                .layoutFont(.caption2)
                                .padding(.horizontal, layout.padding(6))
                                .padding(.vertical, layout.padding(2))
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }
                    }
                    HStack(spacing: layout.spacing(6)) {
                        if !entry.episodeName.isEmpty {
                            Text(entry.episodeName)
                                .layoutFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if isEntryOfflinePlayable(entry) {
                            Text(PlayerStrings.historyDownloaded)
                                .layoutFont(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                    if entry.durationMs > 0 {
                        ProgressBar(
                            watch: Float(entry.positionMs) / Float(entry.durationMs),
                            download: downloadFraction(entry)
                        )
                        .frame(height: max(2, layout.size(4)))
                        Text("\(formatDuration(entry.positionMs)) / \(formatDuration(entry.durationMs))")
                            .layoutFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button(PlayerStrings.historyPlayInternal) { onPlayInternal(entry) }
                Button(PlayerStrings.historyPlayExternal) { onPlayExternal(entry) }
                Button(PlayerStrings.historyCopyLink) { onCopyLink(entry) }
                Divider()
                Button(PlayerStrings.historyDelete, role: .destructive) { model.pendingRemove = entry }
            }
            if episodeCount > 1 {
                Button {
                    if model.expanded.contains(entry.key) {
                        model.expanded.remove(entry.key)
                    } else {
                        model.expanded.insert(entry.key)
                    }
                } label: {
                    Image(systemName: model.expanded.contains(entry.key) ? "chevron.up" : "chevron.down")
                        .frame(width: layout.controlHeight(), height: layout.controlHeight())
                }
                .buttonStyle(.plain)
                .help("\(episodeCount)")
            }
            Menu {
                Button(PlayerStrings.historyPlayInternal) { onPlayInternal(entry) }
                Button(PlayerStrings.historyPlayExternal) { onPlayExternal(entry) }
                Button(PlayerStrings.historyCopyLink) { onCopyLink(entry) }
                Divider()
                Button(PlayerStrings.historyDelete, role: .destructive) { model.pendingRemove = entry }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, layout.padding(16))
        .padding(.vertical, layout.padding(10))
    }

    @ViewBuilder
    private func episodeList(_ entry: HistoryEntry) -> some View {
        let items = sortedEpisodes(entry)
        VStack(spacing: 0) {
            ForEach(items, id: \.key) { key, episode in
                episodeRow(entry, key: key, episode: episode)
            }
        }
        .padding(.leading, layout.padding(28))
        .padding(.trailing, layout.padding(16))
        .padding(.bottom, layout.padding(8))
        .background(Color.secondary.opacity(0.05))
    }

    @ViewBuilder
    private func episodeRow(_ entry: HistoryEntry, key: String, episode: EpisodeProgress) -> some View {
        let status = downloads.status(for: episode.videoUrl)
        HStack(spacing: layout.spacing(8)) {
            if key == entry.episodeKey {
                Image(systemName: "clock.fill")
                    .layoutFont(.caption)
                    .foregroundStyle(Color.accentColor)
            } else {
                Image(systemName: "circle")
                    .layoutFont(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Button {
                onOpenEpisode(entry, key)
            } label: {
                VStack(alignment: .leading, spacing: layout.spacing(3)) {
                    HStack(spacing: layout.spacing(6)) {
                        Text(episode.episodeName.isEmpty ? key : episode.episodeName)
                            .layoutFont(.callout)
                            .lineLimit(1)
                        if episode.sourceInvalid {
                            Text(PlayerStrings.historyInvalidSource)
                                .layoutFont(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Text(statusLabel(status))
                            .layoutFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if episode.durationMs > 0 {
                        ProgressBar(
                            watch: Float(episode.positionMs) / Float(episode.durationMs),
                            download: downloadFraction(episode)
                        )
                        .frame(height: max(2, layout.size(3)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            downloadButton(entry: entry, key: key, episode: episode, status: status)
        }
        .padding(.vertical, layout.padding(5))
        .contextMenu {
            Button(PlayerStrings.historyDownload) { onDownloadEpisode(entry, key) }
            if !episode.videoUrl.isEmpty {
                Button(PlayerStrings.historyRemoveDownload, role: .destructive) {
                    model.pendingRemoveDownload = (entry, key)
                }
            }
        }
    }

    @ViewBuilder
    private func downloadButton(
        entry: HistoryEntry,
        key: String,
        episode: EpisodeProgress,
        status: DownloadStatus
    ) -> some View {
        if !episode.videoUrl.isEmpty {
            switch status {
            case .completed:
                Button {
                    model.pendingRemoveDownload = (entry, key)
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                .buttonStyle(.plain)
                .help(PlayerStrings.historyDownloaded)
            case .downloading, .preparing:
                Button {
                    onPauseDownload(entry, key)
                } label: {
                    Image(systemName: "pause.circle")
                }
                .buttonStyle(.plain)
                .help(PlayerStrings.historyPause)
            case .paused:
                Button {
                    onResumeDownload(entry, key)
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .buttonStyle(.plain)
                .help(PlayerStrings.historyResume)
            case .failed:
                Button {
                    onDownloadEpisode(entry, key)
                } label: {
                    Image(systemName: "arrow.clockwise.circle")
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .help(PlayerStrings.historyFailed)
            default:
                Button {
                    onDownloadEpisode(entry, key)
                } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .buttonStyle(.plain)
                .help(PlayerStrings.historyDownload)
            }
        }
    }

    // MARK: - 辅助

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

    private func isEntryOfflinePlayable(_ entry: HistoryEntry) -> Bool {
        if let episode = entry.episodes[entry.episodeKey], !episode.videoUrl.isEmpty {
            if case .completed = downloads.status(for: episode.videoUrl) { return true }
        }
        if !entry.videoUrl.isEmpty,
           case .completed = downloads.status(for: entry.videoUrl) {
            return true
        }
        return false
    }

    private func downloadFraction(_ entry: HistoryEntry) -> Float {
        guard entry.episodeKey.isEmpty == false,
              let episode = entry.episodes[entry.episodeKey],
              !episode.videoUrl.isEmpty else { return 0 }
        return downloadFraction(episode)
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
    @Published var expanded: Set<String> = []
    @Published var pendingRemove: HistoryEntry?
    @Published var pendingClear = false
    @Published var pendingRemoveDownload: (HistoryEntry, String)?
}

struct ProgressBar: View {
    let watch: Float
    let download: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.2))
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor.opacity(0.35))
                    .frame(width: geo.size.width * CGFloat(min(max(download, 0), 1)))
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor)
                    .frame(width: geo.size.width * CGFloat(min(max(watch, 0), 1)))
            }
        }
    }
}
