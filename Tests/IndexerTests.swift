import XCTest
import CoreData
@testable import CrateApp

/// 索引管线测试：临时目录当 libraryRoot + in-memory Core Data 栈（PersistenceController.makeTestingStack）。
/// 钉死（brief Step 1）：首次索引建 Track / 二次索引幂等 / 消失文件标 missing 不删除（Review Focus #2）。
/// 追加（非钉死）：cover.jpg 同目录回退、missing 文件重现后恢复（决策 D1，见 task-5-report）。
@MainActor
final class IndexerTests: XCTestCase {

    private var controller: PersistenceController!
    private var store: LibraryStore!
    private var indexer: Indexer!
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        store = LibraryStore()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IndexerTests-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 钉死测试（brief Step 1）

    /// 临时目录放 2 个合成 wav（含 INFO chunk）→ index() → fetch 到 2 条 Track，title/artist 正确。
    func test_firstIndexCreatesTracks() async throws {
        try writeWav("song-a.wav", title: "Song A", artist: "Artist A", album: "Album A", year: "2001")
        try writeWav("song-b.wav", title: "Song B", artist: "Artist B", album: "Album B", year: "2002")

        let report = await indexer.index()

        XCTAssertEqual(report.upserted, 2)
        XCTAssertEqual(report.missingMarked, 0)
        XCTAssertEqual(report.unchanged, 0)

        XCTAssertEqual(try fetchTracks().count, 2)

        let a = try track(relativePath: "song-a.wav")
        XCTAssertEqual(a.title, "Song A")
        XCTAssertEqual(a.artist, "Artist A")
        XCTAssertEqual(a.album, "Album A")
        XCTAssertEqual(a.year?.intValue, 2001)
        XCTAssertEqual(a.relativePath, "song-a.wav")
        XCTAssertEqual(a.fileName, "song-a.wav")
        XCTAssertEqual(a.format, "wav")
        XCTAssertEqual(a.localState, "onDevice")
        XCTAssertNotNil(a.id)
        XCTAssertNotNil(a.addedAt)   // R8a：insert 路径必须显式设 addedAt

        let b = try track(relativePath: "song-b.wav")
        XCTAssertEqual(b.title, "Song B")
        XCTAssertEqual(b.artist, "Artist B")
    }

    /// 再跑一次 → upserted=0, unchanged=2（且记录数不翻倍）。
    func test_secondIndexIsIdempotent() async throws {
        try writeWav("song-a.wav", title: "Song A", artist: "Artist A", album: "Album A", year: "2001")
        try writeWav("song-b.wav", title: "Song B", artist: "Artist B", album: "Album B", year: "2002")
        _ = await indexer.index()

        let report = await indexer.index()

        XCTAssertEqual(report.upserted, 0)
        XCTAssertEqual(report.missingMarked, 0)
        XCTAssertEqual(report.unchanged, 2)
        XCTAssertEqual(try fetchTracks().count, 2)
    }

    /// 删掉临时文件 → index() → 记录仍在、localState=="missing"（Review Focus #2：只改 localState，不删记录）。
    func test_vanishedFileMarkedMissingNotDeleted() async throws {
        try writeWav("song-a.wav", title: "Song A", artist: "Artist A", album: "Album A", year: "2001")
        try writeWav("song-b.wav", title: "Song B", artist: "Artist B", album: "Album B", year: "2002")
        _ = await indexer.index()

        try FileManager.default.removeItem(at: tempDir.appendingPathComponent("song-b.wav"))

        let report = await indexer.index()

        XCTAssertEqual(report.upserted, 0)
        XCTAssertEqual(report.missingMarked, 1)

        // 记录永不删除（仍在 2 条），消失的标 missing，未消失的不受影响。
        XCTAssertEqual(try fetchTracks().count, 2)
        let b = try track(relativePath: "song-b.wav")
        XCTAssertEqual(b.localState, "missing")
        let a = try track(relativePath: "song-a.wav")
        XCTAssertEqual(a.localState, "onDevice")
    }

    // MARK: - 追加测试（非钉死）

    /// 无内嵌封面（.wav）+ 同目录 cover.jpg → coverArtData == 文件字节（封面链：内嵌 > 同目录 cover.jpg > nil）。
    func test_coverJpgFallbackWhenNoEmbeddedCover() async throws {
        try writeWav("cover-song.wav", title: "Cover Song", artist: "Artist", album: "Album", year: "2020")
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46,
                         0x00, 0x01, 0xFF, 0xD9])
        try jpeg.write(to: tempDir.appendingPathComponent("cover.jpg"))

        let report = await indexer.index()
        XCTAssertEqual(report.upserted, 1)

        let track = try track(relativePath: "cover-song.wav")
        XCTAssertEqual(track.coverArtData, jpeg)
    }

    /// missing 文件重现 → 原位恢复（决策 D1：tombstone 行不算"库中已有"，重现产生 .upsert 就地更新）。
    func test_reappearedFileRestored() async throws {
        try writeWav("song-a.wav", title: "Song A", artist: "Artist A", album: "Album", year: "2001")
        _ = await indexer.index()
        let addedAtBefore = try track(relativePath: "song-a.wav").addedAt   // 恢复是原位更新：addedAt 不应变

        try FileManager.default.removeItem(at: tempDir.appendingPathComponent("song-a.wav"))
        let gone = await indexer.index()
        XCTAssertEqual(gone.missingMarked, 1)
        XCTAssertEqual(try track(relativePath: "song-a.wav").localState, "missing")

        try writeWav("song-a.wav", title: "Song A v2", artist: "Artist A", album: "Album", year: "2001")
        let back = await indexer.index()

        XCTAssertEqual(back.upserted, 1)
        XCTAssertEqual(try fetchTracks().count, 1)   // 原位更新，不产生第二条
        let track = try track(relativePath: "song-a.wav")
        XCTAssertEqual(track.localState, "onDevice")
        XCTAssertEqual(track.title, "Song A v2")
        XCTAssertEqual(track.addedAt, addedAtBefore)   // 原位恢复不重置 addedAt（首次入库时间不变）
    }

    // MARK: - Helpers

    private func writeWav(_ name: String, title: String, artist: String, album: String, year: String) throws {
        let data = WAVFixtures.info(title: title, artist: artist, album: album, year: year)
        try data.write(to: tempDir.appendingPathComponent(name))
    }

    private func fetchTracks() throws -> [Track] {
        let request = NSFetchRequest<Track>(entityName: "Track")
        return try controller.mainContext.fetch(request)
    }

    private func track(relativePath: String) throws -> Track {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "relativePath == %@", relativePath)
        let fetched = try controller.mainContext.fetch(request)
        guard let found = fetched.first else {
            fatalError("no Track for relativePath \(relativePath)")
        }
        return found
    }
}
