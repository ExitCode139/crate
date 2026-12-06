import Combine
import CoreData
import Foundation
import os

/// 播放协调器（T10，R1 签名钉死）：PlaybackEngine 与 QueueOps 的唯一消费方，T11 UI 的唯一播放入口。
///
/// 分工：
/// - QueueOps（T9 纯函数）决定"下一首是什么"（QueueState 转移）；
/// - 本类决定"怎么播"：URL 解析（store.libraryRootURL + track.relativePath）→ engine.play，
///   以及队列状态的 Core Data 单记录持久化（R5：禁 UserDefaults）。
/// - @MainActor：engine 回调（主 run loop）/ UI 调用 / context.save 统一在主线程。
///
/// R3a：任何经 engine.play() 实际起播 track 的 transition（playNow / 空态首首提升 /
/// advance .play，含 repeat-one 重播）→ 在 fetch 到的 Track 上设 lastPlayedAt，
/// 与队列持久化同一次 `context.save()`（persistState）。
@MainActor
final class PlayerCoordinator: ObservableObject {

    /// 队列状态（四字段 = 持久化同步范围；播放位置不同步，spec 7.4）。
    @Published private(set) var state: QueueState

    /// 播放失败回调（R1 justified addition，默认 nil；R4：错误绝不静默）。
    /// AppModel 接线 → playerError → RootView 中文 alert。
    var onError: ((String) -> Void)?

    /// PrefetchService（T13/R5 justified addition，默认 nil）：nil = 原同步路径；非 nil = 预探分支。
    /// AppModel .ready do 块注入。
    var prefetch: PrefetchService?

    private nonisolated static let logger = Logger(subsystem: "com.example.crate", category: "PlayerCoordinator")

    private let engine: PlaybackEngine
    private let store: LibraryStore
    private let context: NSManagedObjectContext

    /// 暂停时的续播位置（秒）；**永不持久化**（位置不在同步范围）；nil = 无待续位置。
    private var pausedAt: TimeInterval?
    /// 最后一次成功解析的 track 文件 URL（失败路径置 nil）；
    /// togglePlayPause 保位续播 / skipBackward 重启消费。
    private var currentURL: URL?

    init(engine: PlaybackEngine, store: LibraryStore, context: NSManagedObjectContext) {
        self.engine = engine
        self.store = store
        self.context = context
        // 恢复队列状态（R5）：重启后 current/upNext/repeat/shuffle 延续，不自动起播。
        self.state = Self.restoreState(context: context)
        // 自然播完 → 推进队列（与 skipForward 共用 handleAdvance）。
        // 闭包形成于 @MainActor 上下文（非 @Sendable → 继承主 actor 隔离，仓库先例 AppModel.onImportProgress）；
        // AVPlayerEngine 的观察者在主 run loop 触发，运行时恒在主线程。
        engine.onItemFinished = { [weak self] in
            self?.handleAdvance()
        }
    }

    // MARK: - 钉死入口（R1，10 函数）

    /// 立即播放：current = trackID、清空队列、**恒** resolve + play（R3）。
    func playNow(trackID: String) {
        state = QueueOps.playNow(state, trackID: trackID)
        startPlayback(of: trackID)
        persistState()
        // T13/R5：触发点 4 处之一——playNow 尾部预探 upNext 前 normalAdvance 首。
        triggerPrefetch()
    }

    /// 追加到队列尾；仅当 current 变化时（空态首首提升）起播，其余零 engine 动作（R3）。
    func enqueue(trackIDs: [String]) {
        let previous = state
        state = QueueOps.enqueue(state, trackIDs: trackIDs)
        guard state != previous else { return }
        if state.currentTrackID != previous.currentTrackID, let promoted = state.currentTrackID {
            startPlayback(of: promoted)
        }
        persistState()
        // T13/R5：触发点 4 处之一——enqueue 尾部预探。
        triggerPrefetch()
    }

    /// 插队首：零 engine 动作（R3，T9 钉死无 current 提升），仅持久化。
    func playNext(trackID: String) {
        state = QueueOps.playNext(state, trackID: trackID)
        persistState()
        // T13/R5：触发点 4 处之一——playNext 尾部预探（控制器细化披露，plan 只列 3 处）。
        triggerPrefetch()
    }

    /// 暂停/续播切换；无 current track → no-op（零 engine 动作，不 trap）。
    ///
    /// 续播 = 保位重放：协议无 resume（play 是替换式）→ play(currentURL) 后 seek(pausedAt)
    /// （序 R3 钉死）；pausedAt 为 nil → 从头。
    func togglePlayPause() {
        guard let current = state.currentTrackID else { return }
        if engine.isPlaying {
            pausedAt = engine.currentTime
            engine.pause()
        } else if let url = currentURL {
            engine.play(url: url)
            if let pausedAt {
                engine.seek(to: pausedAt)
            }
            pausedAt = nil
        } else {
            // currentURL 已失效（上次 resolve 失败）→ 走完整 resolve 路径；
            // 仍失败则 onError surface（错误绝不静默）。
            startPlayback(of: current)
            persistState()
        }
    }

    /// 跳过下一首：推进队列（与自然播完共用路径，R3）。
    func skipForward() {
        handleAdvance()
    }

    /// 重启当前曲目：state no-op（T9 钉死）+ seek(0) + play(currentURL)（**此序**，R3）；
    /// currentURL 为 nil → no-op（零 engine 动作）。
    func skipBackward() {
        state = QueueOps.skipBackward(state)
        guard let url = currentURL else { return }
        engine.seek(to: 0)
        engine.play(url: url)
        pausedAt = nil
    }

    /// 移动播放位置：透传 engine；暂停中同步 pausedAt（T11 scrub 保位续播消费）。
    func seek(to seconds: TimeInterval) {
        engine.seek(to: seconds)
        if !engine.isPlaying {
            pausedAt = seconds
        }
    }

    /// 循环：off → all → one → off（T9 钉死）；仅持久化。
    func cycleRepeat() {
        state = QueueOps.cycleRepeat(state)
        persistState()
    }

    /// 翻转 shuffle：仅持久化（shuffle 抽选在 advance 内部，T9）。
    func toggleShuffle() {
        state = QueueOps.toggleShuffle(state)
        persistState()
    }

    // MARK: - 只读透传（T11，R1）

    /// 只读透传（T11 R1 justified addition）：Now Playing UI / 锁屏控制中心读 engine 播放状态，零行为变化。
    var isPlaying: Bool { engine.isPlaying }
    var currentTime: TimeInterval { engine.currentTime }
    var duration: TimeInterval? { engine.duration }

    /// （T11 justified addition，report 披露）NowPlayingController 取当前曲目元数据
    /// （MPNowPlayingInfoCenter 标题/艺人/专辑/封面）；只读 fetch，零行为变化。
    func track(withID trackID: String) -> Track? {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", trackID)
        return (try? context.fetch(request))?.first
    }

    // MARK: - T17 条目 2 addition（justified addition，report 披露）

    /// "爱" toggle（T17 条目 2）：与 TrackRow/CarPlayTemplates 同口径
    /// （lovedAt == nil ? Date() : nil）+ save；错误绝不静默 → onError
    /// （→ playerError → RootView 中文 alert）。NowPlayingController likeCommand 消费
    /// （锁屏/控制中心"爱"按钮）；避免第三处 inline 重复（brief 条目 2 建议）。
    func toggleLove(track: Track) {
        track.lovedAt = track.lovedAt == nil ? Date() : nil
        do {
            try context.save()
        } catch {
            onError?("保存爱状态失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 内部

    /// 自然播完 / skipForward 共用路径（R3）：QueueOps.advance →
    /// .play(id) → resolve + play；.stop → 停止（pause + 保留 currentTrackID，R4 stop 语义）。
    private func handleAdvance() {
        // T9 precondition：advance 的 .one 分支对 current 强解包（约定非 nil）。
        // 空态（无 current）无可推进对象 → 直接 stop 语义，不 crash。
        guard state.currentTrackID != nil else {
            stopPlayback()
            persistState()
            return
        }
        let (newState, outcome) = QueueOps.advance(state)
        state = newState
        switch outcome {
        case .play(let trackID):
            startPlayback(of: trackID)
        case .stop:
            stopPlayback()
        }
        persistState()
        // T13/R5：触发点 4 处之一——handleAdvance 尾部预探。
        triggerPrefetch()
    }

    /// T13/R5：触发 prefetch（upNext 前 normalAdvance 首）。prefetch == nil → no-op（原同步路径）。
    private func triggerPrefetch() {
        guard let prefetch, !state.upNext.isEmpty else { return }
        // T13 fix round 1（I1）：直传 state.upNext（已是有序 [String]）——
        // 删冗余 fetch（M1 同点消解），触发点不再丢失队列顺序。
        prefetch.prefetch(trackIDs: state.upNext, limit: PrefetchLimits.normalAdvance)
    }

    /// 解析 track 文件 URL 并起播。失败路径（R4）：不 play + onError + stop 语义
    /// （fetch miss 不自动 advance，防无限循环）；成功路径 R3a：设 lastPlayedAt
    ///（与 persistState 同一次 save）。
    ///
    /// T13/R5：prefetch != nil && localState(for:relativePath) != .onDevice → 预探分支
    /// （Task { await ensureAvailable → stale guard → 重探 localState == .onDevice else stopPlayback + currentURL = nil；然后播放尾部 }），return。
    private func startPlayback(of trackID: String) {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", trackID)
        guard let track = (try? context.fetch(request))?.first else {
            onError?("播放失败：曲库中不存在 ID 为 \(trackID) 的曲目")
            stopPlayback()
            currentURL = nil
            return
        }

        // T13/R5：预探分支（prefetch != nil && localState != .onDevice）
        if let prefetch, prefetch.localState(for: track.relativePath) != .onDevice {
            Task { [weak self] in
                guard let self else { return }
                await prefetch.ensureAvailable(trackID)
                // stale guard：state.currentTrackID == trackID（用户可能已切歌）
                guard self.state.currentTrackID == trackID else { return }
                // 重探 localState == .onDevice else stopPlayback + currentURL = nil
                guard prefetch.localState(for: track.relativePath) == .onDevice else {
                    self.stopPlayback()
                    self.currentURL = nil
                    return
                }
                // 播放尾部（同步/异步两路共用）
                self.playTail(track: track, trackID: trackID)
            }
            return
        }

        // 同步路径：直接播放尾部
        playTail(track: track, trackID: trackID)
    }

    /// T13/R5：播放尾部提取为私有函数（含 fetch-miss 错误路径），同步/异步两路共用——避免复制粘贴分叉。
    private func playTail(track: Track, trackID: String) {
        guard let root = store.libraryRootURL else {
            onError?("播放失败：曲库尚未就绪")
            stopPlayback()
            currentURL = nil
            return
        }
        let url = root.appendingPathComponent(track.relativePath)
        track.lastPlayedAt = Date()   // R3a：persistState 的同一次 save 一并落库
        // T12（R2）：起播前设置增益音量（线性乘子；无分析结果 → 0 dB = ×1）。
        engine.volume = GainMath.volumeMultiplier(
            gainDB: track.replayGainDB.map { Float($0.doubleValue) } ?? 0
        )
        pausedAt = nil
        currentURL = url
        engine.play(url: url)
    }

    /// 停止：pause + 清续播位置；**保留 currentTrackID**（T11 UI 连续性，R4）。
    private func stopPlayback() {
        engine.pause()
        pausedAt = nil
    }

    // MARK: - 持久化（R5：Core Data 单记录，禁 UserDefaults）

    /// 固定记录 id——全库唯一一条队列记录（CloudKit 同步键）。
    private static let queueRecordID = "queue"

    /// 恢复队列状态（init 用）：fetch 允许 `try?`（T7 先例）；fetch miss / decode 失败 → 默认空状态。
    private static func restoreState(context: NSManagedObjectContext) -> QueueState {
        let request = NSFetchRequest<QueueStateRecord>(entityName: "QueueStateRecord")
        request.predicate = NSPredicate(format: "id == %@", queueRecordID)
        guard let data = (try? context.fetch(request))?.first?.data else {
            return QueueState()
        }
        guard let decoded = try? JSONDecoder().decode(QueueState.self, from: data) else {
            // T11（R14，T10 评审 M2 转办）：decode 失败不再静默——记日志后重置空态。
            Self.logger.error("队列状态恢复失败：QueueStateRecord 存储数据无法 decode，重置为空状态")
            return QueueState()
        }
        return decoded
    }

    /// 持久化队列状态：encode → fetch-or-create 记录（id = "queue"）→ save。
    /// 错误绝不静默（R4）：encode / save 任一失败 → onError；**禁 `try?` save**。
    private func persistState() {
        do {
            let data = try JSONEncoder().encode(state)
            let request = NSFetchRequest<QueueStateRecord>(entityName: "QueueStateRecord")
            request.predicate = NSPredicate(format: "id == %@", Self.queueRecordID)
            let record: QueueStateRecord
            if let existing = (try? context.fetch(request))?.first {
                record = existing
            } else {
                record = QueueStateRecord(context: context)
                record.id = Self.queueRecordID
            }
            record.data = data
            try context.save()
        } catch {
            onError?("保存播放队列失败：\(error.localizedDescription)")
        }
    }
}
