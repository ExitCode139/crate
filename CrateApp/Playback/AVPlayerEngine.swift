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

    /// 增益音量（线性乘子，1 = 不变）（T12，R2）：AVPlayer.volume 钳 0...1
    /// 无法正增益 → 存 currentVolume 经 AVAudioMix 应用；setter 对当前 item 即时生效。
    var volume: Float {
        get { currentVolume }
        set {
            currentVolume = newValue
            if let item = player.currentItem {
                item.audioMix = Self.makeAudioMix(volume: currentVolume)
            }
        }
    }

    var onItemFinished: (() -> Void)?

    /// 播放失败回调（T13/R4，错误绝不静默）：AVPlayerItem didFailToPlay → onError。
    var onError: ((String) -> Void)?

    private let player = AVPlayer()
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    /// 当前 item 的 status KVO（T13/R4：加载失败兜底面——模拟器实证 failedToPlayToEndTime
    /// 通知对不可加载文件不触发，status → .failed 才是可靠面）。
    private var statusObservation: NSKeyValueObservation?
    /// 当前增益线性乘子（默认 1 = 不变）；play(url:) 建新 item / setter 时应用。
    private var currentVolume: Float = 1
    /// play(url:) 记录的最近播放 URL（T13/R4：失败 surface 取文件名用）。
    private var lastPlayedURL: URL?
    /// 已 surface 过失败的 item（通知面与 KVO 面去重——同一 item 只 surface 一次）。
    private weak var surfacedFailureItem: AVPlayerItem?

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

        // T13/R4：didFailToPlay 观察者（照 endObserver 模式：init object:nil queue:.main + 身份检查 + deinit 移除）。
        // 加载失败面由 play(url:) 的 status KVO 兜底（模拟器实证通知对不可加载文件不触发）；
        // 两面共用 surfaceFailure，同一 item 去重。
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let item = note.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.surfaceFailure(for: item)
        }
    }

    /// T13/R4：失败 surface（通知面与 status KVO 面共用；同一 item 去重只 surface 一次）。
    /// 文案"播放失败：<文件名>（<error.localizedDescription>）"（R4 钉死）。
    private func surfaceFailure(for item: AVPlayerItem) {
        guard item !== surfacedFailureItem else { return }
        surfacedFailureItem = item
        let fileName = lastPlayedURL?.lastPathComponent ?? "未知文件"
        let message = "播放失败：\(fileName)（\(item.error?.localizedDescription ?? "未知错误")）"
        onError?(message)
    }

    /// 从头播单个文件：替换当前 item（旧 item 的播完通知被身份检查挡掉）。
    /// T12（R2）：replace 前挂增益 mix（currentVolume == 1 → 不挂）。
    func play(url: URL) {
        lastPlayedURL = url   // T13/R4：记录供失败 surface 取文件名。
        let item = AVPlayerItem(url: url)
        item.audioMix = Self.makeAudioMix(volume: currentVolume)
        // T13/R4：status KVO 兜底——加载失败（status → .failed，模拟器实证）时 surface onError。
        // KVO 回调线程不定 → 主队列 surface（与通知面 queue: .main 一致）；身份检查挡已替换 item。
        statusObservation?.invalidate()
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, observed === self.player.currentItem else { return }
                self.surfaceFailure(for: observed)
            }
        }
        player.replaceCurrentItem(with: item)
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

    /// 按指定线性乘子构建 AVAudioMix（T12，R2）。volume == 1（不变）→ nil（不挂 mix）。
    /// 本 SDK（26.2）无 AVAudioMix(inputs:) / AVAudioMixInputParameters(volume:) 等
    /// overlay 便捷初始化器（探针核实，R11⑦）→ AVMutable* + setVolume(_:at:)。
    private static func makeAudioMix(volume: Float) -> AVAudioMix? {
        guard volume != 1 else { return nil }
        let parameters = AVMutableAudioMixInputParameters()
        parameters.setVolume(volume, at: .zero)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
        }
        statusObservation?.invalidate()
    }
}
