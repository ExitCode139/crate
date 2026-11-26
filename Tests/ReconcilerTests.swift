import XCTest
@testable import CrateApp

/// Reconciler 纯逻辑测试：scanned 有 existing 无 → .upsert；existing 有 scanned 无 → .markMissing；两边都有 → 无 op。
/// reconcile 永不产生删除（删除只来自用户显式确认，Task 7）。
final class ReconcilerTests: XCTestCase {

    /// 测试用 ScannedFile 工厂：固定 fileSize/lastModified，fileName 从 relativePath 推导。
    private func f(_ relativePath: String) -> ScannedFile {
        ScannedFile(
            relativePath: relativePath,
            fileName: (relativePath as NSString).lastPathComponent,
            fileSize: 1024,
            lastModified: Date(timeIntervalSince1970: 0)
        )
    }

    /// ReconcileOp 仅 Equatable（不可 Hashable/排序），用多重集比较实现顺序无关断言。
    private func assertOpsEqual(_ actual: [ReconcileOp], _ expected: [ReconcileOp]) {
        XCTAssertEqual(actual.count, expected.count)
        for op in expected {
            XCTAssertTrue(actual.contains(op), "expected \(op) to be present in \(actual)")
        }
    }

    /// existing=[], scanned=[f("a/b.mp3")] → [.upsert(f)]
    func test_newFileProducesUpsert() {
        let file = f("a/b.mp3")
        XCTAssertEqual(Reconciler.reconcile(existingPaths: [], scanned: [file]), [.upsert(file)])
    }

    /// existing=["x/y.wav"], scanned=[] → [.markMissing("x/y.wav")]
    func test_vanishedFileProducesMarkMissing() {
        XCTAssertEqual(
            Reconciler.reconcile(existingPaths: ["x/y.wav"], scanned: []),
            [.markMissing("x/y.wav")]
        )
    }

    /// 两边相同 → []
    func test_unchangedFileNoOp() {
        let file = f("a/b.mp3")
        XCTAssertEqual(Reconciler.reconcile(existingPaths: ["a/b.mp3"], scanned: [file]), [])
    }

    /// 新增+消失+不变混合，op 集合相等（顺序无关）
    func test_mixed() {
        let new1 = f("new/one.mp3")
        let new2 = f("new/two.flac")
        let same = f("same/same.wav")

        let ops = Reconciler.reconcile(
            existingPaths: ["same/same.wav", "gone/a.aiff", "gone/b.m4a"],
            scanned: [new1, new2, same]
        )

        assertOpsEqual(ops, [
            .upsert(new1),
            .upsert(new2),
            .markMissing("gone/a.aiff"),
            .markMissing("gone/b.m4a")
        ])
    }
}
