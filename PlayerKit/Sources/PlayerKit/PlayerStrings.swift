import Foundation

/// PlayerKit 的文案入口。库本身不打包资源，默认返回中文；
/// 宿主可通过 `lookup` 注入自己的本地化查表（见 WebFilm 的 Localization）。
public enum PlayerStrings {
    public static var lookup: (_ key: String, _ fallback: String) -> String = { _, fallback in fallback }

    public static func t(_ key: String, _ fallback: String) -> String {
        lookup(key, fallback)
    }

    public static var playerStatusPreparing: String { t("player.status.preparing", "准备中…") }
    public static var playerStatusPaused: String { t("player.status.paused", "已暂停") }
    public static var playerStatusFailed: String { t("player.status.failed", "下载失败") }
    public static var playerStatusLocal: String { t("player.status.local", "本地缓存") }
    public static func playerStatusDownloading(_ percent: Int) -> String {
        String(format: t("player.status.downloading", "下载中 %1$d%%"), percent)
    }
    public static var playerEpisodes: String { t("player.episodes", "选集") }
    public static var playerClose: String { t("player.close", "关闭") }
    public static var playerRetry: String { t("player.retry", "重试") }
    public static var playerResumeDownload: String { t("player.resumeDownload", "继续下载") }
    public static var playerLocalServerError: String { t("player.localServerError", "本地播放服务启动失败") }
    public static var playerVolume: String { t("player.volume", "音量") }
    public static var playerFullscreen: String { t("player.fullscreen", "全屏") }
    public static var playerExitFullscreen: String { t("player.exitFullscreen", "退出全屏") }
    public static var playerPictureInPicture: String { t("player.pip", "画中画") }
    public static var playerExitPictureInPicture: String { t("player.exitPip", "退出画中画") }
    public static var playerBrightness: String { t("player.brightness", "亮度") }
    public static func gestureVolume(_ percent: Int) -> String {
        String(format: t("gesture.volume", "音量 %1$d%%"), percent)
    }
    public static func gestureBrightness(_ percent: Int) -> String {
        String(format: t("gesture.brightness", "亮度 %1$d%%"), percent)
    }
    public static func gestureSeekForward(_ duration: String) -> String {
        String(format: t("gesture.seekForward", "快进 %1$@"), duration)
    }
    public static func gestureSeekBackward(_ duration: String) -> String {
        String(format: t("gesture.seekBackward", "快退 %1$@"), duration)
    }
    public static var gesturePlay: String { t("gesture.play", "播放") }
    public static var gesturePause: String { t("gesture.pause", "暂停") }

    // MARK: - 设置界面（PlayerSettingsViews）
    public static var playerSettingsTitle: String { t("settings.player.title", "播放器") }
    public static var playerSettingsDesc: String {
        t("settings.player.desc", "默认播放器不是「App 内」时，网页里的线路和集数会直接交给对应播放器。")
    }
    public static var playerWeb: String { t("settings.player.web", "App 内（网页）") }
    public static var playerInternal: String { t("settings.player.internal", "内置播放器") }
    public static var playerExternal: String { t("settings.player.external", "外部播放器") }
    public static var autoDownloadTitle: String { t("settings.autoDownload.title", "Wi-Fi 下自动下载") }
    public static var autoDownloadDesc: String {
        t("settings.autoDownload.desc", "自动下载历史里每部剧的当前集和下一集；系列电影按上映顺序只下载当前部和下一部。")
    }
    public static var accentTitle: String { t("settings.accent.title", "主题颜色") }
    public static var accentDesc: String {
        t("settings.accent.desc", "App 主色、底部导航高亮和播放器进度条会同步变化。")
    }
    public static var gestureSettingsTitle: String { t("settings.gesture.title", "播放器手势") }
    public static var gestureSettingsDesc: String {
        t("settings.gesture.desc", "使用触控板在播放画面上双指上下滑动：左半边调画面亮度（仅播放器内遮罩），右半边调播放器音量（会记住，不改系统音量）。")
    }
    public static var gestureBrightnessSetting: String { t("settings.gesture.brightness", "左侧上下滑调亮度") }
    public static var gestureVolumeSetting: String { t("settings.gesture.volume", "右侧上下滑调音量") }
    public static var gestureSeekSetting: String { t("settings.gesture.seek", "左右滑快进/快退") }
    public static var gestureDoubleTapSetting: String { t("settings.gesture.doubleTap", "触控板双击暂停/播放") }

    public static var historyTitle: String { t("history.title", "观看历史") }
    public static var historyEmpty: String { t("history.empty", "还没有观看记录") }
    public static var historyClear: String { t("history.clear", "清空历史") }
    public static var historyClearConfirm: String { t("history.clear.confirm", "确定清空全部观看历史吗？") }
    public static var historyDelete: String { t("history.delete", "删除") }
    public static var historyDeleteConfirm: String { t("history.delete.confirm", "确定删除这条记录吗？") }
    public static var historyDownload: String { t("history.download", "下载") }
    public static var historyPause: String { t("history.pause", "暂停下载") }
    public static var historyResume: String { t("history.resume", "继续下载") }
    public static var historyRemoveDownload: String { t("history.removeDownload", "删除下载") }
    public static var historyInvalidSource: String { t("history.invalidSource", "源失效") }
    public static var historyDownloaded: String { t("history.downloaded", "已下载") }
    public static var historyDownloading: String { t("history.downloading", "下载中") }
    public static var historyPaused: String { t("history.paused", "已暂停") }
    public static var historyFailed: String { t("history.failed", "下载失败") }
    public static var historyCancel: String { t("common.cancel", "取消") }
    public static var historyConfirm: String { t("common.confirm", "确定") }
    public static var historyPlayInWeb: String { t("history.playInWeb", "App 内播放") }
    public static var historyPlayInternal: String { t("history.playInternal", "内置播放器") }
    public static var historyPlayExternal: String { t("history.playExternal", "外部播放器") }
    public static var historyCopyLink: String { t("history.copyLink", "复制链接") }
}
