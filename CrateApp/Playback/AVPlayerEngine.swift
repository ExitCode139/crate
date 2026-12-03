import AVFoundation

/// AVPlayer 实现的 PlaybackEngine（T10，R2 钉死）：手动 item 管理（禁 AVQueuePlayer），
/// `play(url:)` 替换式（新 AVPlayerItem + replaceCurrentItem + play）。
///
/// onItemFinished：单个 NotificationCenter 观察者（`AVPlayerItem.didPlayToEndTimeNotification`，
/// object: nil，queue: .main），触发前身份检查 `item === player.currentItem`——
/// 被替换/跳过的 item 的播完通知不误触发（R2）；deinit 移除观察者。
///
/// 线程面：非 isolated（协议面不标 @MainActor）；生产路径上所有读写都发生在
/// 主 run loop（coordinator @MainActor + 观察者 queue: .main）。
final class AVPlayerEngine: PlaybackEngine {

    var isPlaying: Bool { player.timeControlStatus == .playing }

    /// item 未加载或时长 indeterminate → nil（R2）。
    var duration: TimeInterval? {
        guard let item = player.currentItem, item.duration.isNumeric else { return nil }
        return item.duration.seconds
    }

    var currentTime: TimeInterval { player.currentTime().seconds }

    var onItemFinished: (() -> Void)?

    private let player = AVPlayer()
    private var endObserver: NSObjectProtocol?

    init() {
        // 单观察者 + 身份检查（R2）：替代"每 item 一个观察者"（替换 item 后旧观察者悬空）。
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.onItemFinished?()
        }
    }

    /// 从头播单个文件：替换当前 item（旧 item 的播完通知被身份检查挡掉）。
    func play(url: URL) {
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        player.play()
    }

    func pause() {
        player.pause()
    }

    /// timescale 600：1/600 秒精度，播放位置显示足够。
    func seek(to seconds: TimeInterval) {
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }
}
