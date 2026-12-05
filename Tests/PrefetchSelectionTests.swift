import XCTest
@testable import CrateApp

/// PrefetchSelection 纯函数测试（T13/R7，4 例，FAIL→PASS）：
/// - plan L520 笔误裁决 [path2, path3]（.downloading 满足条件且 keepOnDevice 幂等）；
/// - limit 截断 / 全本地空集 / unknown-state skip。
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
}
