import XCTest
import CoreData
@testable import CrateApp

/// PrefetchSelection 纯函数测试（T13/R7，4 例，FAIL→PASS）：
/// - plan L520 笔误裁决 [path2, path3]（.downloading 满足条件且 keepOnDevice 幂等）；
/// - limit 截断 / 全本地空集 / unknown-state skip。
///
/// T13 fix round 1（I1）+1 顺序保证例：seed 5 轨，重排按 trackIDs（upNext）传入序。
final class PrefetchSelectionTests: XCTestCase {

    /// states=[onDevice,onDemand,downloading,missing,onDemand], limit=2 → [path2, path3]（R2 裁决）。
    func test_selectsFirstNonLocalInOrder() {
        let paths = ["path1", "path2", "path3", "path4", "path5"]
        let states: [String: TrackLocalState] = [
            "path1": .onDevice,
            "path2": .onDemand,
            "path3": .downloading,
            "path4": .missing,
            "path5": .onDemand,
        ]

        let result = PrefetchSelection.selection(upcomingPaths: paths, localStates: states, limit: 2)

        XCTAssertEqual(result, ["path2", "path3"], "R2：.downloading 满足条件且 keepOnDevice 幂等")
    }

    /// 5 个非本地、limit=3 → 前 3 个。
    func test_limitRespected() {
        let paths = ["a", "b", "c", "d", "e"]
        let states: [String: TrackLocalState] = [
            "a": .onDemand, "b": .downloading, "c": .onDemand,
            "d": .onDemand, "e": .downloading,
        ]

        let result = PrefetchSelection.selection(upcomingPaths: paths, localStates: states, limit: 3)

        XCTAssertEqual(result, ["a", "b", "c"])
    }

    /// 全 onDevice → []。
    func test_allLocalReturnsEmpty() {
        let paths = ["x", "y"]
        let states: [String: TrackLocalState] = ["x": .onDevice, "y": .onDevice]

        let result = PrefetchSelection.selection(upcomingPaths: paths, localStates: states, limit: 5)

        XCTAssertEqual(result, [])
    }

    /// unknown-state（字典缺 key）→ skip（R2）。
    func test_unknownStateSkipped() {
        let paths = ["p1", "p2", "p3"]
        let states: [String: TrackLocalState] = ["p1": .onDemand, "p3": .downloading]  // p2 缺 key

        let result = PrefetchSelection.selection(upcomingPaths: paths, localStates: states, limit: 5)

        XCTAssertEqual(result, ["p1", "p3"], "unknown-state skip")
    }

    /// T13 fix round 1（I1）端到端顺序保证：seed 5 轨（fetch 顺序不定），
    /// reorderTracks 按 trackIDs 传入序（模拟 state.upNext 乱序）重排 →
    /// selection 取 upNext 前序中的非本地项（而非 fetch 序）。
    /// 注：真实 .onDemand/.downloading 无法在测试 FS 构造（需 iCloud 占位），
    /// 非本地态经 localStates map 模拟（selection 为纯函数，输入可控）。
    @MainActor
    func test_reorderTracksFollowsUpNextOrder() throws {
        let controller = PersistenceController.makeTestingStack()
        for id in ["t1", "t2", "t3", "t4", "t5"] {
            let track = Track(context: controller.mainContext)
            track.id = id
            track.title = id
            track.fileName = "\(id).mp3"
            track.format = "mp3"
            track.fileSize = NSNumber(value: 5)
            track.localState = "onDevice"
            track.relativePath = "\(id).mp3"
            track.addedAt = Date()
        }
        try controller.mainContext.save()

        let fetched = try controller.mainContext.fetch(NSFetchRequest<Track>(entityName: "Track"))
        // upNext 序与 seed/fetch 序可区分：t3, t1, t5, t2, t4
        let upNext = ["t3", "t1", "t5", "t2", "t4"]
        let reordered = PrefetchService.reorderTracks(fetched, byIDs: upNext)
        XCTAssertEqual(reordered.map(\.id), upNext, "I1：按 trackIDs 传入序重排（fetch 序不定）")

        // selection 取 upNext 前序的非本地项：t3 onDemand 选中 → t1/t5 onDevice skip → t2 选中（limit=2 截断）
        let states: [String: TrackLocalState] = [
            "t3.mp3": .onDemand, "t1.mp3": .onDevice, "t5.mp3": .onDevice,
            "t2.mp3": .onDemand, "t4.mp3": .onDemand,
        ]
        let selected = PrefetchSelection.selection(
            upcomingPaths: reordered.map(\.relativePath),
            localStates: states,
            limit: 2
        )
        XCTAssertEqual(selected, ["t3.mp3", "t2.mp3"], "I1：selection 取 upNext 序前导非本地项")
    }
}
