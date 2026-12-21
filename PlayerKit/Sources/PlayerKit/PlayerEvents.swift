import Foundation

/// 播放进度、切集、源变化等事件回传给宿主。
public protocol PlayerProgressListener: AnyObject {
    func onProgress(
        key: String,
        episodeKey: String,
        episodeName: String,
        positionMs: Int64,
        durationMs: Int64
    )
    func onLastPlayerChanged(key: String, player: PlayerType)
    func onVideoUrl(key: String, videoUrl: String, episodeKey: String)
    func onEpisodeChanged(key: String, episodeKey: String, episodeName: String)
}

/// PlayerKit 与宿主之间的总线，避免 PlayerKit 反向依赖站点逻辑。
public enum PlayerEvents {
    public static weak var listener: PlayerProgressListener?
    /// 宿主在源失效/下载失败时重新搜索并替换源。
    public static var repairHandler: ((PlayerRepairRequest, @escaping (Bool) -> Void) -> Void)?
    /// 播放器切集/准备播放某一集时，宿主负责创建下载任务并插队（只播本地）。
    public static var prepareEpisode: ((_ historyKey: String, _ episodeKey: String, _ episodeName: String, _ url: String) -> Void)?
    /// 宿主在播放中需要调整浮层透明度时调用。
    public static var overlayAlpha: Float = 0.82
}
