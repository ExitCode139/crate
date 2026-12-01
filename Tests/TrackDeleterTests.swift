import XCTest
import CoreData
@testable import CrateApp

/// TrackDeleter 删除执行器测试（T7 裁决 3，强制单测）：
/// (a) 有本地文件的 track → 文件离开原路径（进废纸篓，只断言离开原路径、不断言废纸篓位置）
///     + 记录消失 + PlaylistItem 级联消失（Track.playlistItems = Cascade，R8b）；
/// (b) missing 文件 → 只删记录，绝不 crash。
/// setUp 模式复制 IndexerTests：临时目录 + makeTestingStack()。
@MainActor
final class TrackDeleterTests: XCTestCase {

    private var controller: PersistenceController!
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrackDeleterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        controller = nil
        try await super.tearDown()
    }

    // MARK: - 钉死用例（裁决 3）

    /// (a) 文件存在 → 进废纸篓 → 记录删 → PlaylistItem 级联删。
    ///
    /// 注：真实废纸篓 API（FileManager.trashItem）在**模拟器**上必失败
    ///（"the volume … doesn't have one"，本 task 实测确认：模拟器的卷没有废纸篓），
    /// 故在 OS 边界注入确定性的"移走"操作，断言裁决 3 钉死的三点：
    /// 文件离开原路径 + 记录消失 + PlaylistItem 级联消失。
    /// 真实 trashItem 路径 = 生产默认参数（TrackDeleter.trash），真机可恢复性留 T16 手工验证。
    func test_deleteTrackWithFile_movesFileRecordGoneItemsCascaded() throws {
        let fileURL = tempDir.appendingPathComponent("a.mp3")
        try Data([0x48, 0x65, 0x6C, 0x6C, 0x6F]).write(to: fileURL) // 内容无意义，存在即可
        // 模拟"废纸篓"的注入目标（tempDir 内独立目录）。
        let trashDir = tempDir.appendingPathComponent("trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)

        let context = controller.mainContext
        let track = insertTrack(relativePath: "a.mp3")
        // 一条挂在歌单下的 PlaylistItem，验证级联。
        let playlist = Playlist(context: context)
        playlist.id = UUID().uuidString
        playlist.name = "测试歌单"
        playlist.isSmart = NSNumber(value: false)
        playlist.createdAt = Date()
        let item = PlaylistItem(context: context)
        item.id = UUID().uuidString
        item.playlist = playlist
        item.track = track
        item.orderIndex = NSNumber(value: 1)
        try context.save()

        try TrackDeleter.delete(track: track, fileURL: fileURL, context: context) { url in
            // 模拟"移入废纸篓"：文件离开原路径（真 trashItem 在模拟器无卷可进，见上方注）。
            try FileManager.default.moveItem(
                at: url,
                to: trashDir.appendingPathComponent(url.lastPathComponent)
            )
        }

        // 文件离开原路径（裁决 3：只断言这一点，不断言废纸篓位置——环境相关）。
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
        // 记录消失。
        XCTAssertEqual(fetchCount(entityName: "Track"), 0)
        // PlaylistItem 级联消失（Track.playlistItems = Cascade）。
        XCTAssertEqual(fetchCount(entityName: "PlaylistItem"), 0)

        // 补充（裁决 3 边界）：trash 操作失败 → 抛错且记录保留、文件原位（无中间状态）。
        struct SimulatedTrashFailure: Error {}
        let fileURL2 = tempDir.appendingPathComponent("b.mp3")
        try Data([0x42]).write(to: fileURL2)
        let track2 = insertTrack(relativePath: "b.mp3")
        var caught: Error?
        do {
            try TrackDeleter.delete(track: track2, fileURL: fileURL2, context: context) { _ in
                throw SimulatedTrashFailure()
            }
        } catch {
            caught = error
        }
        XCTAssertNotNil(caught, "trash 失败必须抛错（不静默）")
        XCTAssertEqual(fetchCount(entityName: "Track"), 1, "trash 失败后记录必须保留")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL2.path), "trash 失败后文件必须留在原位")
    }

    /// (b) missing 文件（文件不在）→ 只删记录，不碰文件系统，绝不 crash。
    func test_deleteTrackWithMissingFile_recordOnlyNoCrash() throws {
        let context = controller.mainContext
        let track = insertTrack(relativePath: "gone.mp3", localState: "missing")
        let missingURL = tempDir.appendingPathComponent("gone.mp3")
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingURL.path), "前置：文件确实不存在")

        try TrackDeleter.delete(track: track, fileURL: missingURL, context: context)

        XCTAssertEqual(fetchCount(entityName: "Track"), 0)
    }

    // MARK: - Helpers

    private func insertTrack(relativePath: String, localState: String = "onDevice") -> Track {
        let context = controller.mainContext
        let track = Track(context: context)
        track.id = UUID().uuidString
        track.title = relativePath
        track.fileName = (relativePath as NSString).lastPathComponent
        track.format = (relativePath as NSString).pathExtension
        track.fileSize = NSNumber(value: 5)
        track.localState = localState
        track.relativePath = relativePath
        track.addedAt = Date()
        try? context.save()
        return track
    }

    private func fetchCount(entityName: String) -> Int {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: entityName)
        return (try? controller.mainContext.count(for: request)) ?? -1
    }
}
