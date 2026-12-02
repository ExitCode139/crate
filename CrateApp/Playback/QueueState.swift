import Foundation

/// 播放队列状态（T9：纯值类型——R5：无 FS、无 Core Data、无 UserDefaults、无 Logger、不标 @MainActor，
/// 线程由 T10 PlayerCoordinator 承载）。
///
/// 签名钉死（R1）：T10/11/14/15 四方消费，零 drift。
struct QueueState: Codable, Equatable {
    var currentTrackID: String?
    var upNext: [String]
    var repeatMode: RepeatMode
    var shuffleOn: Bool

    /// 默认值 init（R6 justified addition，report 披露）：测试构造与 T10 零状态初始化的便捷入口；
    /// 参数标签与属性一一对应，不改变钉死类型面。
    init(
        currentTrackID: String? = nil,
        upNext: [String] = [],
        repeatMode: RepeatMode = .off,
        shuffleOn: Bool = false
    ) {
        self.currentTrackID = currentTrackID
        self.upNext = upNext
        self.repeatMode = repeatMode
        self.shuffleOn = shuffleOn
    }
}

/// 重复模式。cycle 顺序由 QueueOps.cycleRepeat 钉死：off → all → one → off。
enum RepeatMode: String, Codable, CaseIterable {
    case off
    case one
    case all
}

/// advance 的结果：播放下一首（带 trackID）或停止（队列耗尽）。
enum AdvanceOutcome: Equatable {
    case play(String)
    case stop
}
