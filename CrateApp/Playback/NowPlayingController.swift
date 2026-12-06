import Foundation
import MediaPlayer
import UIKit

/// Now Playing / 锁屏 / 控制中心控制器（T11，R1 签名钉死：init(coordinator:) + start()）：
/// - MPNowPlayingInfoCenter 推送 title/artist/album/artwork/elapsed/duration/rate；
/// - MPRemoteCommandCenter 接线：play/pause/togglePlayPause/nextTrack/previousTrack/skipForward/
///   skipBackward/changePlaybackPosition/shuffle/repeat（justified additions，report 披露）。
///
/// 进度机制（T11 裁决 R2）：1s Timer（主 run loop `.common` 模式，[weak self]）替代 plan 的
/// "periodic time observer"——T10 锁定协议面无 AVPlayer observer 出口（AVPlayer 是 AVPlayerEngine
/// 私有，协议只暴露只读 currentTime/duration）；stop()/deinit invalidate。
///
/// 元数据（T11 裁决 R6）：只推非 nil 键。nowPlayingInfo 的曲目元数据键是 MPMediaItemProperty*
/// 常量（SDK 头 MPMediaItem.h）；elapsed/rate 用 MPNowPlayingInfoProperty*（会话专用键，
/// 头 MPNowPlayingInfoCenter.h）。coverArtData 非 nil → MPMediaItemArtwork 置 artwork 键，
/// nil / 图片解码失败 → 整键省略。currentTrackID 变化时才 fetch（缓存），
/// 避免每秒 tick 都走一次 Core Data fetch。
///
/// iOS 26.2 SDK 适配（report 披露）：
/// - MPMediaItemArtwork 无 init(data:)（从未有）——指定初值为 init(boundsSize:requestHandler:)，
///   经 UIImage(data:) 构造；
/// - MPRemoteCommandCenter 经 MPRemoteCommandCenter.shared() 访问（ObjC +sharedCommandCenter 在 Swift 导入为 shared()）；
///   shuffle/repeat 命令属性是 changeShuffleModeCommand / changeRepeatModeCommand，
///   状态属性是 currentShuffleType / currentRepeatType；
/// - MPChangePlaybackPositionCommand 无 progressEventArguments（R2 原文的 15s 步进无法设置，
///   省略，默认进度事件行为）；
/// - 锁屏"上一首/下一首"实际触发 nextTrack/previousTrack 命令（skipForward/Backward 是
///   MPSkipIntervalCommand 区间快进快退），两组同时接同一 coordinator 方法。
@MainActor
final class NowPlayingController {

    private let coordinator: PlayerCoordinator

    private var timer: Timer?
    private var started = false

    /// 元数据缓存：fetch 时对应的 currentTrackID（nil = 无当前曲目，元数据为空）。
    private var cachedTrackID: String?
    private var cachedMetadata: [String: Any] = [:]

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
    }

    /// 幂等：重复调用 no-op（R1）。AppModel 在 player 就绪（.ready 路径）时调用。
    func start() {
        guard !started else { return }
        started = true
        configureRemoteCommands()
        startTimer()
        // 首次立即推送（不等首个 1s tick）：锁屏/控制中心状态即刻正确。
        updateNowPlayingInfo()
    }

    /// 停止：invalidate 进度 Timer（幂等；stop 后可再 start()）。
    func stop() {
        timer?.invalidate()
        timer = nil
        started = false
    }

    deinit {
        // R2：Timer invalidate（仓库先例：AVPlayerEngine deinit 移除观察者）。
        timer?.invalidate()
    }

    // MARK: - 进度 Timer（R2）

    /// 1s tick，主 run loop `.common` 模式（控件跟踪期间——如 seek 拖动——也触发）。
    /// 闭包形成于 @MainActor 上下文（非 @Sendable → 继承主 actor 隔离，仓库先例
    /// PlayerCoordinator.init 的 onItemFinished）；Timer 挂在 RunLoop.main，运行时恒在主线程。
    private func startTimer() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateNowPlayingInfo()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 每 tick：从 coordinator 读 currentTime/duration/isPlaying → 更新 MPNowPlayingInfoCenter
    /// （R2）；顺带同步 shuffle/repeat 命令状态（覆盖 App 内 UI 触发的状态变化，≤1s 滞后）。
    private func updateNowPlayingInfo() {
        let trackID = coordinator.state.currentTrackID
        if trackID != cachedTrackID {
            cachedTrackID = trackID
            cachedMetadata = makeMetadata(for: trackID)
        }

        var info = cachedMetadata
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = coordinator.currentTime
        info[MPMediaItemPropertyPlaybackDuration] = coordinator.duration ?? 0
        // R2：rate 随 isPlaying 1.0 / 0.0。
        info[MPNowPlayingInfoPropertyPlaybackRate] = coordinator.isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        syncCommandStates()
    }

    /// 元数据（R6）：非 nil 键才推；artwork 数据 nil / 解码失败 → 整键省略。
    private func makeMetadata(for trackID: String?) -> [String: Any] {
        var metadata: [String: Any] = [:]
        guard let trackID, let track = coordinator.track(withID: trackID) else {
            return metadata
        }
        if let title = track.title {
            metadata[MPMediaItemPropertyTitle] = title
        }
        if let artist = track.artist {
            metadata[MPMediaItemPropertyArtist] = artist
        }
        if let album = track.album {
            metadata[MPMediaItemPropertyAlbumTitle] = album
        }
        // R6：coverArtData 非 nil → 推 artwork。MPMediaItemArtwork 指定初值
        // init(boundsSize:requestHandler:)（无 init(data:)），经 UIImage 构造；
        // 图片解码失败 → 省略整键（与 nil 同语义）。
        if let coverArtData = track.coverArtData, let uiImage = UIImage(data: coverArtData) {
            metadata[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: uiImage.size) { _ in uiImage }
        }
        return metadata
    }

    // MARK: - MPRemoteCommandCenter（R2 接线）

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        // R2：所有 handler 经 Task { @MainActor in } 跳主线程（coordinator 是 @MainActor）。
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.togglePlayPause() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.togglePlayPause() }
            return .success
        }
        // justified addition（report 披露）：部分单键播放/暂停走该命令，一并接线。
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.togglePlayPause() }
            return .success
        }
        // 锁屏/控制中心"上一首/下一首"按钮触发 nextTrack/previousTrack；
        // skipForward/skipBackward 是 MPSkipIntervalCommand（区间快进快退），两组同接
        // 同一 coordinator 方法（report 披露）。
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.skipForward() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.skipBackward() }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.skipForward() }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.skipBackward() }
            return .success
        }
        // R2 原文的 progressEventArguments 15s 步进在 iOS 26.2 SDK 不存在——省略（report 披露）。
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            // handler 参数静态类型 MPRemoteCommandEvent，下转型取 positionTime。
            guard let seekEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.coordinator.seek(to: seekEvent.positionTime) }
            return .success
        }
        center.changeShuffleModeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.toggleShuffle() }
            return .success
        }
        center.changeRepeatModeCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.coordinator.cycleRepeat() }
            return .success
        }

        // T17 条目 2（RCC"爱"）：锁屏/控制中心"爱"按钮 → toggle lovedAt（TrackRow 同口径，
        // 经 PlayerCoordinator.toggleLove）；save 错误经 onError → playerError → RootView alert
        //（错误绝不静默）。isActive 回写由 syncCommandStates 每 tick 同步（≤1s 滞后）。
        center.likeCommand.localizedTitle = "喜欢"
        center.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self,
                      let trackID = self.coordinator.state.currentTrackID,
                      let track = self.coordinator.track(withID: trackID) else { return }
                self.coordinator.toggleLove(track: track)
            }
            return .success
        }

        // 初始状态同步（后续由 tick 同步）。
        syncCommandStates()
    }

    /// shuffle/repeat/like 命令状态显示同步（控制中心"正在播放"卡片按钮态）：
    /// 状态属性为 currentShuffleType / currentRepeatType（SDK 头 MPRemoteCommand.h）。
    private func syncCommandStates() {
        let center = MPRemoteCommandCenter.shared()
        center.changeShuffleModeCommand.currentShuffleType = coordinator.state.shuffleOn ? .items : .off
        switch coordinator.state.repeatMode {
        case .off:
            center.changeRepeatModeCommand.currentRepeatType = .off
        case .all:
            center.changeRepeatModeCommand.currentRepeatType = .all
        case .one:
            center.changeRepeatModeCommand.currentRepeatType = .one
        }
        // T17 条目 2：like 按钮态同步——isEnabled = 有当前曲目；isActive = lovedAt 非 nil
        // （App 内 TrackRow toggle 后 ≤1s 同步，锁屏态与 App 内一致）。lovedAt 可在
        // currentTrackID 不变时变化 → 不能按 trackID 缓存，每 tick fetch 一次
        // （小库规模、主 context；CarPlay R6 同披露口径，report 披露）。
        if let trackID = coordinator.state.currentTrackID,
           let track = coordinator.track(withID: trackID) {
            center.likeCommand.isEnabled = true
            center.likeCommand.isActive = track.lovedAt != nil
        } else {
            center.likeCommand.isEnabled = false
        }
    }
}
