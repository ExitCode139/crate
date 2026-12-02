import XCTest
@testable import CrateApp

/// QueueOps 纯队列状态机测试（T9）。
///
/// 规则钉死（控制器裁决）：
/// - R4：随机性一律注入固定闭包——`{ 0.0 }`（永远第一首）、`{ 0.999 }`（最后索引）、
///   捕获序列的闭包（断言抽取顺序精确）。**禁真随机**。
/// - R3：绝不构造 `.one` + `currentTrackID == nil` 组合（crash by design，plan 钉死 force-unwrap）；
///   必测非 crash 路径：`.all` + current==nil + upNext 空 → `.stop`、空态 → `.stop`。
/// - R5：纯逻辑任务，无 FS/Core Data/UserDefaults，无 setUp/tearDown 资源，不标 @MainActor。
///
/// 覆盖 plan 8 区：playNow 替换 / enqueue 追加+首曲提升 / playNext 插队 / advance 顺序消费 /
/// advance 末尾 .off→.stop / .all→回绕 / .one→重播当前 / shuffle 确定性抽取 + cycleRepeat 三态。
final class QueueOpsTests: XCTestCase {

    // MARK: - (1) playNow 替换队列

    /// playNow：current = trackID，upNext = []（替换队列）；repeat/shuffle 为用户偏好，不随切歌重置。
    func test_playNow_replacesQueue() {
        let s = QueueState(currentTrackID: "a", upNext: ["b", "c"], repeatMode: .all, shuffleOn: true)

        let r = QueueOps.playNow(s, trackID: "d")

        XCTAssertEqual(r.currentTrackID, "d")
        XCTAssertEqual(r.upNext, [])
        XCTAssertEqual(r.repeatMode, .all)
        XCTAssertTrue(r.shuffleOn)
    }

    // MARK: - (2) enqueue 追加 + 首曲提升

    /// enqueue：追加到 upNext 末尾，current 不变。
    func test_enqueue_appendsToTail() {
        let s = QueueState(currentTrackID: "a", upNext: ["b"])

        let r = QueueOps.enqueue(s, trackIDs: ["c", "d"])

        XCTAssertEqual(r.currentTrackID, "a")
        XCTAssertEqual(r.upNext, ["b", "c", "d"])
    }

    /// enqueue：trackIDs 空 → 状态完全不变。
    func test_enqueue_emptyArray_stateUnchanged() {
        let s = QueueState(currentTrackID: "a", upNext: ["b"], repeatMode: .one, shuffleOn: true)

        XCTAssertEqual(QueueOps.enqueue(s, trackIDs: []), s)
    }

    /// enqueue：current == nil 且非空 → 第一首变 current，其余进 upNext（首曲提升）。
    func test_enqueue_noCurrent_promotesFirst() {
        let s = QueueState() // current = nil, upNext = []

        let r = QueueOps.enqueue(s, trackIDs: ["a", "b", "c"])

        XCTAssertEqual(r.currentTrackID, "a")
        XCTAssertEqual(r.upNext, ["b", "c"])
    }

    /// enqueue：current == nil 但 upNext 已有内容 → 第一首变 current，其余**追加到既有 upNext 末尾**。
    func test_enqueue_noCurrent_withExistingUpNext_appendsRest() {
        let s = QueueState(upNext: ["x"])

        let r = QueueOps.enqueue(s, trackIDs: ["a", "b"])

        XCTAssertEqual(r.currentTrackID, "a")
        XCTAssertEqual(r.upNext, ["x", "b"])
    }

    // MARK: - (3) playNext 插队

    /// playNext：插入 upNext[0]。
    func test_playNext_insertsAtFront() {
        let s = QueueState(currentTrackID: "a", upNext: ["b", "c"])

        let r = QueueOps.playNext(s, trackID: "z")

        XCTAssertEqual(r.currentTrackID, "a")
        XCTAssertEqual(r.upNext, ["z", "b", "c"])
    }

    /// playNext：**无 current 提升**（plan 严格读法）——current == nil 时也只插入 upNext。
    func test_playNext_noCurrentPromotion() {
        let s = QueueState()

        let r = QueueOps.playNext(s, trackID: "z")

        XCTAssertNil(r.currentTrackID)
        XCTAssertEqual(r.upNext, ["z"])
    }

    // MARK: - (4) advance 顺序消费（非 shuffle）

    /// advance（shuffleOn=false）：连取 upNext 队首，current 依次前移。
    func test_advance_sequentialConsumesUpNext() {
        let s = QueueState(upNext: ["a", "b", "c"])

        let (r1, o1) = QueueOps.advance(s)
        XCTAssertEqual(o1, .play("a"))
        XCTAssertEqual(r1.currentTrackID, "a")
        XCTAssertEqual(r1.upNext, ["b", "c"])

        let (r2, o2) = QueueOps.advance(r1)
        XCTAssertEqual(o2, .play("b"))
        XCTAssertEqual(r2.currentTrackID, "b")
        XCTAssertEqual(r2.upNext, ["c"])

        let (r3, o3) = QueueOps.advance(r2)
        XCTAssertEqual(o3, .play("c"))
        XCTAssertEqual(r3.currentTrackID, "c")
        XCTAssertEqual(r3.upNext, [])
    }

    // MARK: - (5) advance 末尾 .off → .stop

    /// upNext 空 + repeat .off → (s, .stop)，状态不变。
    func test_advance_endRepeatOff_stops() {
        let s = QueueState(currentTrackID: "c") // upNext = []

        let (r, o) = QueueOps.advance(s)

        XCTAssertEqual(o, .stop)
        XCTAssertEqual(r, s)
    }

    // MARK: - (6) advance 末尾 .all → 回绕

    /// upNext 空 + .all + current 非空：upNext = [current]（current 重回队首、current 不变），.play(current)。
    /// 状态模型无历史，可回绕的对象只有 current（R2.3）→ 末歌循环。再抽一次形成循环。
    func test_advance_endRepeatAll_wrapsCurrent() {
        let s = QueueState(currentTrackID: "c", repeatMode: .all)

        let (r1, o1) = QueueOps.advance(s)
        XCTAssertEqual(o1, .play("c"))
        XCTAssertEqual(r1.currentTrackID, "c", "current 不变")
        XCTAssertEqual(r1.upNext, ["c"], "R2.3：upNext = [current]")

        // 回绕后再次 advance：抽到刚入队的 current → 循环成立（末歌循环）。
        let (r2, o2) = QueueOps.advance(r1)
        XCTAssertEqual(o2, .play("c"))
        XCTAssertEqual(r2.currentTrackID, "c")
        XCTAssertEqual(r2.upNext, [])
    }

    // MARK: - (7) advance .one → 重播当前

    /// .one 在 advance 入口直接返回 (s, .play(current))——upNext 非空也不消费，状态完全不变。
    func test_advance_repeatOne_replaysCurrentAtEntry() {
        let s = QueueState(currentTrackID: "a", upNext: ["b", "c"], repeatMode: .one)

        let (r, o) = QueueOps.advance(s)

        XCTAssertEqual(o, .play("a"))
        XCTAssertEqual(r, s, "状态必须完全不变")
    }

    // MARK: - (8) shuffle 确定性抽取（固定 random 闭包）

    /// shuffle + `{ 0.0 }`：idx = Int(0.0 * 3) = 0 → 永远第一首。
    func test_shuffle_randomZero_picksFirst() {
        let s = QueueState(upNext: ["a", "b", "c"], shuffleOn: true)

        let (r, o) = QueueOps.advance(s, random: { 0.0 })

        XCTAssertEqual(o, .play("a"))
        XCTAssertEqual(r.currentTrackID, "a")
        XCTAssertEqual(r.upNext, ["b", "c"])
    }

    /// shuffle + `{ 0.999 }`：idx = Int(0.999 * 3) = 2 → 最后索引。
    func test_shuffle_randomNearOne_picksLast() {
        let s = QueueState(upNext: ["a", "b", "c"], shuffleOn: true)

        let (r, o) = QueueOps.advance(s, random: { 0.999 })

        XCTAssertEqual(o, .play("c"))
        XCTAssertEqual(r.currentTrackID, "c")
        XCTAssertEqual(r.upNext, ["a", "b"])
    }

    /// shuffle + 序列闭包 [0.5, 0.0, 0.999]：断言抽取顺序精确。
    /// 0.5*3=1.5→idx1→b；0.0→idx0→a；0.999*1=0.999→idx0→c。
    func test_shuffle_sequenceClosure_exactDrawOrder() {
        let draws = [0.5, 0.0, 0.999]
        var i = 0
        let random: () -> Double = {
            defer { i += 1 }
            return draws[i]
        }

        let s = QueueState(upNext: ["a", "b", "c"], shuffleOn: true)

        let (r1, o1) = QueueOps.advance(s, random: random)
        XCTAssertEqual(o1, .play("b"))
        XCTAssertEqual(r1.upNext, ["a", "c"])

        let (r2, o2) = QueueOps.advance(r1, random: random)
        XCTAssertEqual(o2, .play("a"))
        XCTAssertEqual(r2.upNext, ["c"])

        let (r3, o3) = QueueOps.advance(r2, random: random)
        XCTAssertEqual(o3, .play("c"))
        XCTAssertEqual(r3.upNext, [])
    }

    /// shuffle + upNext 空 + .all + current 非空："用 current 重排回池子再抽"= 池子 = [current] 唯一，
    /// 抽出 = current 本身：current 不变、upNext = []、.play(current)（状态完全不变）。
    func test_shuffle_emptyPoolRepeatAll_replaysCurrent() {
        let s = QueueState(currentTrackID: "a", repeatMode: .all, shuffleOn: true)

        let (r, o) = QueueOps.advance(s, random: { 0.5 })

        XCTAssertEqual(o, .play("a"))
        XCTAssertEqual(r, s, "current 不变、upNext = []")
    }

    /// shuffle + upNext 空 + .off → .stop。
    func test_shuffle_emptyPoolRepeatOff_stops() {
        let s = QueueState(currentTrackID: "a", shuffleOn: true)

        let (r, o) = QueueOps.advance(s, random: { 0.0 })

        XCTAssertEqual(o, .stop)
        XCTAssertEqual(r, s)
    }

    // MARK: - 边缘例（R3 指定的非 crash 路径必测）

    /// 空态（current == nil, upNext == []）+ .off → .stop，不 crash。
    func test_advance_emptyState_stops() {
        let s = QueueState()

        let (r, o) = QueueOps.advance(s, random: { 0.0 })

        XCTAssertEqual(o, .stop)
        XCTAssertEqual(r, s)
    }

    /// .all + current == nil + upNext 空 → .stop（R3 必测；shuffle 开/关两条路径）。
    func test_advance_repeatAll_nilCurrent_emptyQueue_stops() {
        let off = QueueState(repeatMode: .all)
        let (r1, o1) = QueueOps.advance(off, random: { 0.0 })
        XCTAssertEqual(o1, .stop)
        XCTAssertEqual(r1, off)

        let on = QueueState(repeatMode: .all, shuffleOn: true)
        let (r2, o2) = QueueOps.advance(on, random: { 0.0 })
        XCTAssertEqual(o2, .stop)
        XCTAssertEqual(r2, on)
    }

    // MARK: - skipBackward / toggleShuffle / cycleRepeat

    /// skipBackward：v1 = state no-op（返回 s 不变）；重启动作由 T10 PlayerCoordinator 执行。
    func test_skipBackward_stateNoOp() {
        let s = QueueState(currentTrackID: "a", upNext: ["b"], repeatMode: .one, shuffleOn: true)

        XCTAssertEqual(QueueOps.skipBackward(s), s)
    }

    /// toggleShuffle：双向翻转。
    func test_toggleShuffle_flipsBothWays() {
        let off = QueueState()
        let on = QueueState(shuffleOn: true)

        XCTAssertTrue(QueueOps.toggleShuffle(off).shuffleOn)
        XCTAssertFalse(QueueOps.toggleShuffle(on).shuffleOn)
    }

    /// cycleRepeat：off → all → one → off（序钉死）；其余字段不动。
    func test_cycleRepeat_offToAllToOneToOff() {
        XCTAssertEqual(QueueOps.cycleRepeat(QueueState()).repeatMode, .all)
        XCTAssertEqual(QueueOps.cycleRepeat(QueueState(repeatMode: .all)).repeatMode, .one)
        XCTAssertEqual(QueueOps.cycleRepeat(QueueState(repeatMode: .one)).repeatMode, .off)

        let s2 = QueueState(currentTrackID: "a", upNext: ["b"], shuffleOn: true)
        let r = QueueOps.cycleRepeat(s2)
        XCTAssertEqual(r.currentTrackID, "a")
        XCTAssertEqual(r.upNext, ["b"])
        XCTAssertTrue(r.shuffleOn)
    }
}
