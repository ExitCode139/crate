import XCTest
import CoreData
import Combine
@testable import CrateApp

/// Task 8 裁决 1 修复验证（KVO → ObservableObject 桥）：
/// 1. 探针结论钉死——NSManagedObject @NSManaged 属性 KVO 在 set 时同步触发、save 不重发
///    （KVOProbeTests 2026-12-11 实测；桥机制的前提）；
/// 2. TrackObservation 桥行为——行展示属性变更 → objectWillChange；非展示属性不触发。
@MainActor
final class TrackObservationTests: XCTestCase {

    private var controller: PersistenceController!
    private var context: NSManagedObjectContext!
    private var track: Track!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        context = controller.mainContext
        track = Track(context: context)
        track.id = "obs"
        track.fileName = "obs.mp3"
        track.format = "mp3"
        track.localState = "onDevice"
        track.relativePath = "obs.mp3"
        track.fileSize = NSNumber(value: 0)
    }

    override func tearDown() async throws {
        track = nil
        context = nil
        controller = nil
        try await super.tearDown()
    }

    /// KVO 时机钉死（桥前提）：set 即同步触发（未 save），save 不重发——
    /// TrackInfoSheet 每改即 save，set 时信号已覆盖「保存时机的观察信号」。
    func test_kvoFiresOnSet_notOnSave() throws {
        var fired = 0
        let observation = track.observe(\.title, options: [.new]) { _, _ in fired += 1 }

        track.title = "探针标题"
        XCTAssertEqual(fired, 1, "KVO 应在 set 时同步触发（未 save）")
        try context.save()
        XCTAssertEqual(fired, 1, "save 不应重发 KVO（探针实证：set 时已触发）")

        observation.invalidate()
    }

    /// 桥行为：TrackRow.body 读取集的任一属性变更 → objectWillChange 触发一次
    /// （title/artist/fileName/coverArtData/lovedAt/localState/duration）。
    /// KVO set 时同步触发 + 主线程 send → 断言同步成立。
    func test_objectWillChangeFiresOnRowDisplayedAttributes() {
        let observation = TrackObservation(track)
        var fired = 0
        let cancellable = observation.objectWillChange.sink { fired += 1 }
        defer { cancellable.cancel() }

        let mutations: [(String, () -> Void)] = [
            ("title", { self.track.title = "新标题" }),
            ("artist", { self.track.artist = "新艺术家" }),
            ("fileName", { self.track.fileName = "new.mp3" }),
            ("coverArtData", { self.track.coverArtData = Data([1, 2, 3]) }),
            ("lovedAt", { self.track.lovedAt = Date() }),
            ("localState", { self.track.localState = "missing" }),
            ("duration", { self.track.duration = NSNumber(value: 123) }),
        ]
        for (name, mutate) in mutations {
            let before = fired
            mutate()
            XCTAssertEqual(fired, before + 1, "\(name) 变更应触发 objectWillChange 一次")
        }
    }

    /// 观察范围钉死：行内不展示的属性（album/year/genre/replayGainDB——TrackInfoSheet
    /// 只读行由 binding 自驱动）不触发——无多余失效。
    func test_objectWillChangeDoesNotFireOnUnobservedAttributes() {
        let observation = TrackObservation(track)
        var fired = 0
        let cancellable = observation.objectWillChange.sink { fired += 1 }
        defer { cancellable.cancel() }

        track.album = "专辑"
        track.year = NSNumber(value: 2001)
        track.genre = "流派"
        track.replayGainDB = NSNumber(value: -6)
        XCTAssertEqual(fired, 0, "行内不展示的属性不应触发 objectWillChange")
    }
}
