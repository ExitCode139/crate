import XCTest
import CoreData
@testable import CrateApp

/// Task 8 裁决 2 验证：播种模式清库（Indexer.resetLibrary）——「改题/建歌单后二次播种
/// → 干净状态还原」钉死。
///
/// 背景：Reconciler「两边都有 → 无 op」使重播种不幂等——上一 journey 的合法写入
/// （TrackInfoSheet 改题 / 用户歌单创建）跨运行持久化，污染后续 journey 的 stem 断言
/// （task-8-report 全量套件实测 7 项挂）。-UITestSeed 分支播种前清库（AppModel.start()）。
/// 曲库文件保留（与真实播种一致：ImportService 原子覆盖同名文件），清的是 Core Data 记录。
@MainActor
final class SeedLibraryResetTests: XCTestCase {

    private var controller: PersistenceController!
    private var store: LibraryStore!
    private var indexer: Indexer!
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        store = LibraryStore()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SeedLibraryResetTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        store.libraryRootURL = tempDir
        indexer = Indexer(store: store, context: controller.mainContext)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        indexer = nil
        store = nil
        controller = nil
        try await super.tearDown()
    }

    /// 播种 → 污染（改题 + 建用户歌单 + 加歌单，等价 Task 8 旅程的合法写入）
    /// → resetLibrary → Track/Playlist/PlaylistItem 三实体归零。
    func test_resetLibrary_clearsTracksPlaylistsAndItems() async throws {
        try writeFixture("song-a.wav", title: "Song A")
        try writeFixture("song-b.wav", title: "Song B")
        let firstReport = await indexer.index()
        XCTAssertEqual(firstReport.upserted, 2)

        try contaminate()

        try Indexer.resetLibrary(context: controller.mainContext)

        XCTAssertEqual(try count("Track"), 0, "清库后 Track 应归零")
        XCTAssertEqual(try count("Playlist"), 0, "清库后 Playlist 应归零")
        XCTAssertEqual(try count("PlaylistItem"), 0, "清库后 PlaylistItem 应归零")
    }

    /// 清库后重播种（再 index，文件仍在）→ 干净状态还原：标题回到文件元数据
    /// （非污染值）、歌单归零、记录数恢复——「二次播种重置改题/歌单」钉死。
    func test_reseedAfterReset_restoresCleanState() async throws {
        try writeFixture("song-a.wav", title: "Song A")
        let firstReport = await indexer.index()
        XCTAssertEqual(firstReport.upserted, 1)

        try contaminate()

        try Indexer.resetLibrary(context: controller.mainContext)
        let reseedReport = await indexer.index()

        XCTAssertEqual(reseedReport.upserted, 1, "清库后文件应全部重新 upsert")
        let restored = try fetchTracks().first
        XCTAssertEqual(restored?.title, "Song A", "标题应还原为文件元数据（非污染值）")
        XCTAssertEqual(try count("Playlist"), 0, "歌单应归零")
        XCTAssertEqual(try count("PlaylistItem"), 0, "歌单成员应归零")
    }

    // MARK: - helpers

    /// 等价 Task 8 旅程 2/3 的合法写入：改最顶曲目题 + 建用户歌单并把该曲目加入。
    private func contaminate() throws {
        guard let track = try fetchTracks().first else {
            XCTFail("前置失败：库中无 Track")
            return
        }
        track.title = "污染标题"
        let playlist = Playlist(context: controller.mainContext)
        playlist.id = UUID().uuidString
        playlist.name = "污染歌单"
        playlist.isSmart = NSNumber(value: false)
        playlist.createdAt = Date()
        let item = PlaylistItem(context: controller.mainContext)
        item.id = UUID().uuidString
        item.playlist = playlist
        item.track = track
        item.orderIndex = NSNumber(value: 1)
        try controller.mainContext.save()
    }

    private func writeFixture(_ name: String, title: String) throws {
        let data = WAVFixtures.info(title: title, artist: "Artist", album: "Album", year: "2024")
        try data.write(to: tempDir.appendingPathComponent(name))
    }

    private func fetchTracks() throws -> [Track] {
        let request = NSFetchRequest<Track>(entityName: "Track")
        return try controller.mainContext.fetch(request)
    }

    private func count(_ entityName: String) throws -> Int {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: entityName)
        return try controller.mainContext.count(for: request)
    }
}
