import Foundation

/// 纯队列操作（T9）：全部静态纯函数——无 FS、无 Core Data、无 UserDefaults、无 Logger、
/// 不标 @MainActor（线程由 T10 coordinator 承载，R5）。
///
/// 签名钉死（R1）：T10/11/14/15 四方消费，零 drift。`QueueOps` 为无 case 的命名空间 enum。
enum QueueOps {

    /// 立即播放：current = trackID，upNext = []（替换队列）。
    /// repeatMode/shuffleOn 是用户偏好，不随切歌重置。
    static func playNow(_ s: QueueState, trackID: String) -> QueueState {
        var s = s
        s.currentTrackID = trackID
        s.upNext = []
        return s
    }

    /// 追加到 upNext 末尾；currentTrackID == nil 且 trackIDs 非空 → 第一首变 current、其余进 upNext；
    /// trackIDs 空 → 状态不变。
    static func enqueue(_ s: QueueState, trackIDs: [String]) -> QueueState {
        var s = s
        guard !trackIDs.isEmpty else { return s }
        if s.currentTrackID == nil {
            s.currentTrackID = trackIDs.first
            s.upNext.append(contentsOf: trackIDs.dropFirst())
        } else {
            s.upNext.append(contentsOf: trackIDs)
        }
        return s
    }

    /// 插入 upNext[0]。**无 current 提升**（plan 严格读法，R2）：current == nil 时也仅入队。
    static func playNext(_ s: QueueState, trackID: String) -> QueueState {
        var s = s
        s.upNext.insert(trackID, at: 0)
        return s
    }

    /// 前进一首。决策树（顺序钉死，R2）：
    /// 1. `.one` → 入口直接返回 (s, .play(current))；
    /// 2. 非 shuffle + upNext 非空 → 取队首；
    /// 3. 非 shuffle + upNext 空 → `.all` 且 current 非空 → upNext = [current]（current 重回队首、current 不变）、.play(current)；
    ///    否则 → (s, .stop)；
    /// 4. shuffle + upNext 非空 → idx = Int(random() * upNext.count)（random() ∈ [0,1) → idx ∈ [0,count)，公式钉死）；
    /// 5. shuffle + upNext 空 → `.all` 且 current 非空 → 池子 = [current] 唯一（状态无历史），抽出 = current 本身；否则 → (s, .stop)。
    ///
    /// 空态（current == nil, upNext == []）→ `.off`/`.all` 均 .stop，不 crash。
    ///
    /// - Parameter random: 随机源注入（R4 可测性）；默认真随机仅供生产路径，测试一律传固定闭包。
    static func advance(_ s: QueueState, random: () -> Double = { .random(in: 0..<1) }) -> (QueueState, AdvanceOutcome) {
        // precondition（R3 钉死注释）：仅当 repeatMode == .one 时调用方保证 currentTrackID != nil
        //（T10 只在 onItemFinished 事件调用 advance，彼时 current 必非空）。
        if s.repeatMode == .one {
            return (s, .play(s.currentTrackID!))
        }

        if !s.shuffleOn {
            if let first = s.upNext.first {
                var s = s
                s.upNext.removeFirst()
                s.currentTrackID = first
                return (s, .play(first))
            }
            // upNext 空：plan "([原队列首], .play(首))" 在状态模型（无历史）下的唯一可执行解读
            //（R2.3）——可回绕的对象只有 current：多首歌队 = 末歌循环、单首歌队 = 该歌循环。
            if s.repeatMode == .all, let current = s.currentTrackID {
                var s = s
                s.upNext = [current]
                return (s, .play(current))
            }
            return (s, .stop)
        }

        // shuffleOn == true
        if !s.upNext.isEmpty {
            var s = s
            let idx = Int(random() * Double(s.upNext.count))
            let picked = s.upNext.remove(at: idx)
            s.currentTrackID = picked
            return (s, .play(picked))
        }
        if s.repeatMode == .all, let current = s.currentTrackID {
            // "用 current 重排回池子再抽"：状态无历史，池子 = [current] 唯一（R2.5），
            // 池子大小为 1 → 抽出 = current 本身，与 random() 取值无关。
            var s = s
            let pool: [String] = [current]
            let picked = pool[Int(random() * Double(pool.count))]
            return (s, .play(picked))
        }
        return (s, .stop)
    }

    /// v1：重启当前曲目 = **state no-op**（返回 s 不变）；重启动作由 T10 PlayerCoordinator 执行
    ///（状态机不查播放位置，plan 钉死）。
    static func skipBackward(_ s: QueueState) -> QueueState {
        s
    }

    /// 翻转 shuffleOn。
    static func toggleShuffle(_ s: QueueState) -> QueueState {
        var s = s
        s.shuffleOn.toggle()
        return s
    }

    /// 循环：off → all → one → off（序钉死）；其余字段不动。
    static func cycleRepeat(_ s: QueueState) -> QueueState {
        var s = s
        switch s.repeatMode {
        case .off:
            s.repeatMode = .all
        case .all:
            s.repeatMode = .one
        case .one:
            s.repeatMode = .off
        }
        return s
    }
}
