import Foundation

/// 播放引擎协议（T10，R1 签名钉死）：PlayerCoordinator（T10）与 T11 UI 消费，零 drift。
///
/// 设计（R2）：
/// - `play(url:)` 是**替换式**：从头播单个文件，实现内部替换当前 item；
///   队列推进归 QueueOps + PlayerCoordinator，不在协议面。
/// - `onItemFinished` 仅"自然播完"触发（非手动 skip）；实现（AVPlayerEngine）
///   只由 item 播完通知触发并做身份检查，被替换 item 的尾音通知不触发。
/// - 三个只读属性（isPlaying/duration/currentTime）供 UI 展示（T11 Now Playing）。
protocol PlaybackEngine: AnyObject {
    var isPlaying: Bool { get }
    /// 总时长（秒）；item 未加载 / 时长未定 → nil（UI 显示占位）。
    var duration: TimeInterval? { get }
    var currentTime: TimeInterval { get }
    func play(url: URL)
    func pause()
    func seek(to seconds: TimeInterval)
    /// 自然播完回调（非手动 skip）；nil = 未监听。
    var onItemFinished: (() -> Void)? { get set }
}
