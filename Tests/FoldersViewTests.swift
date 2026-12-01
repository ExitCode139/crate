import XCTest
import CoreData
@testable import CrateApp

/// FoldersView.topFolder 分组口径测试（T7 Fix round 1 / F2）：
/// 根目录散文件（relativePath 无 "/"）→ "根目录"；子目录文件 → 首段。
/// （F2 bug：旧实现 split("/").first 对无 "/" 路径也非空，guard-else 不可达，
/// 根散文件各自成了带文件夹图标的"单首歌文件夹"。）
@MainActor
final class FoldersViewTests: XCTestCase {

    private var controller: PersistenceController!
    private var context: NSManagedObjectContext!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        context = controller.mainContext
    }

    override func tearDown() async throws {
        context = nil
        controller = nil
        try await super.tearDown()
    }

    // MARK: - 钉死用例（F2）

    func test_topFolderRootFileToRootFolderSubdirFileToFirstSegment() {
        // 根目录散文件（无 "/"）→ "根目录"。
        let rootFile = makeTrack(relativePath: "Ping.m4a")
        XCTAssertEqual(FoldersView.topFolder(of: rootFile), FoldersView.rootFolderName)
        XCTAssertEqual(FoldersView.topFolder(of: rootFile), "根目录")

        // 子目录文件 → 首段。
        let nested = makeTrack(relativePath: "Jazz/Deep/Blue.m4a")
        XCTAssertEqual(FoldersView.topFolder(of: nested), "Jazz")
    }

    // MARK: - Helpers

    /// topFolder 只读 relativePath；对象在 context 中创建即可，无需 save。
    private func makeTrack(relativePath: String) -> Track {
        let track = Track(context: context)
        track.id = UUID().uuidString
        track.fileName = (relativePath as NSString).lastPathComponent
        track.relativePath = relativePath
        return track
    }
}
