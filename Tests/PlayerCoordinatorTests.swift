import XCTest
import CoreData
@testable import CrateApp

/// PlayerCoordinator 测试（T10/R8 钉死 ≥10 例，FAIL→PASS）：
/// - plan 4 个命名例：playNow URL / advance / repeat-one / relaunch 恢复；
/// - 边缘：手动 advance、skipBackward 重启+no-op、togglePlayPause 保位续播+no-op、
///   队列耗尽 stop、root nil 错误 surface、fetch miss 错误 surface、repeat+shuffle 持久化、
///   enqueue 零动作/空态首首提升；
/// - R3a（plan L410）：实际起播 → Track.lastPlayedAt 更新（与 R5 同一次 save），
///   断言在 test_itemFinishedAdvancesQueue / test_repeatOneReplaysCurrent。
///
/// 测试栈：in-memory 容器（PersistenceController.makeTestingStack）+ seed Track（id/relativePath/title）+
/// LibraryStore 直接设 libraryRootURL 为临时目录 URL（@Published var，@testable 可见）。
/// coordinator @MainActor → 测试类标 @MainActor（Swift 5.9，仓库先例 LocalStateTrackerTests）。
///
/// shuffle 的 advance 不在 coordinator 层测：advance 的 random 默认 = 真随机且签名钉死无注入点；
/// shuffle 语义由 T9 QueueOpsTests 的固定闭包全覆盖（R8）。
@MainActor
final class PlayerCoordinatorTests: XCTestCase {

    private var controller: PersistenceController!
    private var store: LibraryStore!
    private var tempDir: URL!
    private var engine: FakeEngine!
    private var coordinator: PlayerCoordinator!
    private var errors: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        store = LibraryStore()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlayerCoordinatorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        store.libraryRootURL = tempDir
        engine = FakeEngine()
        coordinator = PlayerCoordinator(engine: engine, store: store, context: controller.mainContext)
        coordinator.onError = { [weak self] message in
            self?.errors.append(message)
        }
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        coordinator = nil
        engine = nil
        store = nil
        controller = nil
        errors = []
        try await super.tearDown()
    }

    // MARK: - plan 4 个命名例

    /// playNow(t1) → engine.play 收到 t1 的正确 URL + state.currentTrackID == t1。
    func test_playNowLoadsFirstURL() {
        seedTrack(id: "t1")

        coordinator.playNow(trackID: "t1")

        XCTAssertEqual(coordinator.state.currentTrackID, "t1")
        XCTAssertEqual(coordinator.state.upNext, [])
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")])
        XCTAssertTrue(engine.isPlaying)
    }

    /// enqueue [t2] 后触发 onItemFinished → engine.play 收到 t2 URL；
    /// R3a：实际起播 → t2.lastPlayedAt 更新（与队列持久化同一次 save）。
    func test_itemFinishedAdvancesQueue() {
        seedTrack(id: "t1")
        seedTrack(id: "t2")
        coordinator.playNow(trackID: "t1")
        coordinator.enqueue(trackIDs: ["t2"])
        XCTAssertEqual(coordinator.state.upNext, ["t2"])
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")])  // enqueue 单独零 engine 动作

        engine.onItemFinished?()  // 模拟自然播完

        XCTAssertEqual(coordinator.state.currentTrackID, "t2")
        XCTAssertEqual(coordinator.state.upNext, [])
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1"), expectedURL(for: "t2")])
        XCTAssertNotNil(fetchTrack(id: "t2")?.lastPlayedAt, "R3a：实际起播 → lastPlayedAt 更新")
    }

    /// repeatMode = .one + onItemFinished → 同一 URL 再播（R3a：重播同样更新 lastPlayedAt）。
    func test_repeatOneReplaysCurrent() {
        seedTrack(id: "t1")
        coordinator.playNow(trackID: "t1")
        coordinator.cycleRepeat() // off → all
        coordinator.cycleRepeat() // all → one
        XCTAssertEqual(coordinator.state.repeatMode, .one)

        engine.onItemFinished?()

        XCTAssertEqual(coordinator.state.currentTrackID, "t1")
        XCTAssertEqual(coordinator.state.upNext, [])
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1"), expectedURL(for: "t1")])
        XCTAssertNotNil(fetchTrack(id: "t1")?.lastPlayedAt)
    }

    /// state 变更 → 新 coordinator 实例（同容器）恢复出相同 QueueState（不含位置）。
    func test_queueStateRestoredOnRelaunch() {
        seedTrack(id: "t1")
        seedTrack(id: "t2")
        coordinator.playNow(trackID: "t1")
        coordinator.enqueue(trackIDs: ["t2"])
        coordinator.toggleShuffle()
        let original = coordinator.state

        let engine2 = FakeEngine()
        let coordinator2 = PlayerCoordinator(engine: engine2, store: store, context: controller.mainContext)

        XCTAssertEqual(coordinator2.state, original)
        XCTAssertEqual(coordinator2.state.currentTrackID, "t1")
        XCTAssertEqual(coordinator2.state.upNext, ["t2"])
        XCTAssertTrue(coordinator2.state.shuffleOn)
        XCTAssertTrue(engine2.calls.isEmpty, "恢复不触发播放")
    }

    // MARK: - 边缘

    /// 手动 advance 路径（skipForward）同 onItemFinished。
    func test_skipForwardAdvances() {
        seedTrack(id: "t1")
        seedTrack(id: "t2")
        coordinator.playNow(trackID: "t1")
        coordinator.enqueue(trackIDs: ["t2"])

        coordinator.skipForward()

        XCTAssertEqual(coordinator.state.currentTrackID, "t2")
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1"), expectedURL(for: "t2")])
    }

    /// skipBackward：state no-op（T9 钉死）+ 重启当前 = seek(0) + play 同 URL（序 R3 钉死）。
    func test_skipBackwardRestartsCurrent() {
        seedTrack(id: "t1")
        coordinator.playNow(trackID: "t1")
        let playCallsBefore = engine.playURLs.count

        coordinator.skipBackward()

        XCTAssertEqual(coordinator.state.currentTrackID, "t1")
        XCTAssertEqual(coordinator.state.upNext, [])
        XCTAssertEqual(Array(engine.calls.suffix(2)), [
            FakeEngine.Call(kind: .seek, url: nil, seconds: 0),
            FakeEngine.Call(kind: .play, url: expectedURL(for: "t1"), seconds: nil),
        ])
        XCTAssertEqual(engine.playURLs.count, playCallsBefore + 1)
    }

    /// skipBackward：current == nil → no-op，零 engine 调用。
    func test_skipBackwardNoOpWhenNoCurrent() {
        coordinator.skipBackward()

        XCTAssertNil(coordinator.state.currentTrackID)
        XCTAssertTrue(engine.calls.isEmpty)
    }

    /// togglePlayPause：pause → pausedAt = engine.currentTime；
    /// resume → play(currentURL) + seek(to: pausedAt)（保位续播——协议无 resume，play 是替换式）。
    func test_togglePlayPauseResumesAtPausedPosition() {
        seedTrack(id: "t1")
        coordinator.playNow(trackID: "t1")
        engine.currentTime = 7.5  // 模拟播到 7.5s

        coordinator.togglePlayPause()  // → pause
        XCTAssertEqual(engine.lastCall?.kind, .pause)
        XCTAssertFalse(engine.isPlaying)

        coordinator.togglePlayPause()  // → 保位续播
        XCTAssertEqual(Array(engine.calls.suffix(2)), [
            FakeEngine.Call(kind: .play, url: expectedURL(for: "t1"), seconds: nil),
            FakeEngine.Call(kind: .seek, url: nil, seconds: 7.5),
        ])
        XCTAssertTrue(engine.isPlaying)
    }

    /// togglePlayPause：current == nil → no-op 不 trap。
    func test_togglePlayPauseNoOpWhenNoCurrent() {
        coordinator.togglePlayPause()

        XCTAssertNil(coordinator.state.currentTrackID)
        XCTAssertTrue(engine.calls.isEmpty)
    }

    /// 队列耗尽（.off + 最后一首 + onItemFinished）→ engine.play 不再被调 + pause 被调 + state 保留 current（R4 stop 语义）。
    func test_queueExhaustedStops() {
        seedTrack(id: "t1")
        coordinator.playNow(trackID: "t1")

        engine.onItemFinished?()  // .off + upNext 空 → .stop

        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")], ".stop → 不再 play")
        XCTAssertEqual(engine.lastCall?.kind, .pause)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(coordinator.state.currentTrackID, "t1", "stop 保留 current（不 nil，T11 UI 连续性）")
        XCTAssertEqual(coordinator.state.upNext, [])
    }

    /// libraryRootURL == nil → playNow → onError 被调 + engine.play 未被调 + 不 trap。
    func test_rootNilSurfacesError() {
        seedTrack(id: "t1")
        store.libraryRootURL = nil

        coordinator.playNow(trackID: "t1")

        XCTAssertFalse(errors.isEmpty, "错误绝不静默：onError 应被调")
        XCTAssertTrue(engine.playURLs.isEmpty)
        XCTAssertEqual(coordinator.state.currentTrackID, "t1")
    }

    /// onItemFinished 时 fetch miss（track 已被删）→ onError + stop 语义（不再自动 advance，防无限循环）。
    func test_trackMissingSurfacesError() {
        seedTrack(id: "t1")
        coordinator.playNow(trackID: "t1")
        coordinator.enqueue(trackIDs: ["ghost"])  // Core Data 无记录

        engine.onItemFinished?()

        XCTAssertFalse(errors.isEmpty, "错误绝不静默：onError 应被调")
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")], "fetch miss → 不 play")
        XCTAssertEqual(engine.lastCall?.kind, .pause, "stop 语义")
        XCTAssertEqual(coordinator.state.currentTrackID, "ghost", "state 保留 advance 结果")
        XCTAssertEqual(coordinator.state.upNext, [])
    }

    /// cycleRepeat / toggleShuffle 变更后 → 新实例恢复出相同值（持久化，R5）。
    func test_cycleRepeatAndToggleShufflePersist() {
        seedTrack(id: "t1")
        coordinator.playNow(trackID: "t1")
        coordinator.cycleRepeat()   // off → all
        coordinator.toggleShuffle() // false → true
        let original = coordinator.state

        let engine2 = FakeEngine()
        let coordinator2 = PlayerCoordinator(engine: engine2, store: store, context: controller.mainContext)

        XCTAssertEqual(coordinator2.state, original)
        XCTAssertEqual(coordinator2.state.repeatMode, .all)
        XCTAssertTrue(coordinator2.state.shuffleOn)
    }

    /// current 存在时 enqueue → 仅追加，零 engine 动作（R3）。
    func test_enqueueAppendsWithoutPlaying() {
        seedTrack(id: "t1")
        seedTrack(id: "t2")
        coordinator.playNow(trackID: "t1")

        coordinator.enqueue(trackIDs: ["t2"])

        XCTAssertEqual(coordinator.state.currentTrackID, "t1")
        XCTAssertEqual(coordinator.state.upNext, ["t2"])
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")])
    }

    /// 空态 enqueue → 首首提升 + resolve+play（仅第一首）。
    func test_enqueuePromotesFirstFromEmpty() {
        seedTrack(id: "t1")
        seedTrack(id: "t2")

        coordinator.enqueue(trackIDs: ["t1", "t2"])

        XCTAssertEqual(coordinator.state.currentTrackID, "t1")
        XCTAssertEqual(coordinator.state.upNext, ["t2"])
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")])
    }

    // MARK: - T13 prefetch 接线（R7，+2）

    /// .missing 失败面：prefetch 接线 + track 文件不存在 → ensureAvailable → onError 恰一次含"缺失"+ FakeEngine 零 play。
    func test_missingTrackSurfacesError() async throws {
        seedTrack(id: "t1")
        // 不创建实际文件（relativePath = t1.mp3，但 tempDir/t1.mp3 不存在）→ state(for:) → .missing

        let tracker = LocalStateTracker(mainContext: controller.mainContext, onStorageError: { _ in })
        tracker.setLibraryRootURL(tempDir)
        let prefetchService = PrefetchService(mainContext: controller.mainContext, tracker: tracker)
        // R4：prefetchService.onError → coordinator.onError（错误绝不静默，surface 到 UI）。
        prefetchService.onError = { [weak self] message in
            self?.errors.append(message)
        }
        coordinator.prefetch = prefetchService

        coordinator.playNow(trackID: "t1")

        // ensureAvailable 是 async，等待其完成（Task.sleep ~300ms yield）
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertEqual(errors.count, 1, ".missing → onError 恰一次")
        XCTAssertTrue(errors.first?.contains("缺失") == true, "错误文案应含'缺失'，实际：\(errors.first ?? "nil")")
        XCTAssertTrue(engine.playURLs.isEmpty, ".missing → FakeEngine 零 play")
    }

    /// .onDevice 快路径：prefetch 接线 + 真实空文件 → 规则1 .onDevice → 同步路径照播。
    func test_onDeviceFastPathPlaysImmediately() throws {
        seedTrack(id: "t1")
        // 创建实际文件（tempDir/t1.mp3）→ state(for:) → probe 成功 → classify 规则1（非 ubiquitous）→ .onDevice

        let fileURL = tempDir.appendingPathComponent("t1.mp3")
        try Data().write(to: fileURL)  // 空文件即可（coordinator 只解析 URL，不读内容）

        let tracker = LocalStateTracker(mainContext: controller.mainContext, onStorageError: { _ in })
        tracker.setLibraryRootURL(tempDir)
        let prefetchService = PrefetchService(mainContext: controller.mainContext, tracker: tracker)
        coordinator.prefetch = prefetchService

        coordinator.playNow(trackID: "t1")

        // .onDevice → 同步路径（prefetch != nil && localState == .onDevice → 不走 ensureAvailable）
        XCTAssertEqual(engine.playURLs, [expectedURL(for: "t1")], ".onDevice → 同步路径照播")
        XCTAssertTrue(errors.isEmpty, ".onDevice → 零错误")
    }

    // MARK: - Helpers

    /// seed Track 记录（id 显式；coordinator 只解析 URL 不查文件存在性，无需真实音频文件）。
    private func seedTrack(id: String) {
        let relativePath = "\(id).mp3"
        let track = Track(context: controller.mainContext)
        track.id = id
        track.title = id
        track.fileName = (relativePath as NSString).lastPathComponent
        track.format = (relativePath as NSString).pathExtension
        track.fileSize = NSNumber(value: 5)
        track.localState = "onDevice"
        track.relativePath = relativePath
        track.addedAt = Date()
        try? controller.mainContext.save()
    }

    private func expectedURL(for trackID: String) -> URL {
        tempDir.appendingPathComponent("\(trackID).mp3")
    }

    private func fetchTrack(id: String) -> Track? {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", id)
        return (try? controller.mainContext.fetch(request))?.first
    }
}

// MARK: - 记录型播放引擎（R8）

/// 实现 PlaybackEngine，记录 play/pause/seek 调用序列（断言用）；
/// isPlaying/currentTime/duration 测试内部可控（协议面只 get，不加协议成员）。
final class FakeEngine: PlaybackEngine {
    struct Call: Equatable {
        enum Kind: Equatable { case play, pause, seek }
        let kind: Kind
        let url: URL?
        let seconds: TimeInterval?
    }

    private(set) var calls: [Call] = []
    var playURLs: [URL] { calls.compactMap(\.url) }
    var lastCall: Call? { calls.last }

    var isPlaying: Bool
    var currentTime: TimeInterval
    var duration: TimeInterval?
    var onItemFinished: (() -> Void)?

    init(isPlaying: Bool = false, currentTime: TimeInterval = 0) {
        self.isPlaying = isPlaying
        self.currentTime = currentTime
        self.duration = 10
    }

    func play(url: URL) {
        calls.append(Call(kind: .play, url: url, seconds: nil))
        isPlaying = true
    }

    func pause() {
        calls.append(Call(kind: .pause, url: nil, seconds: nil))
        isPlaying = false
    }

    func seek(to seconds: TimeInterval) {
        calls.append(Call(kind: .seek, url: nil, seconds: seconds))
    }
}
