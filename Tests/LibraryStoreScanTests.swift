import XCTest
@testable import CrateApp

/// LibraryStore.scan 真实文件系统覆盖（临时目录，无需 iCloud）：手写 relativePath 前缀剥离 + 扩展名白名单。
@MainActor
final class LibraryStoreScanTests: XCTestCase {

    private var store: LibraryStore!
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        store = LibraryStore()
        let fm = FileManager.default
        tempDir = fm.temporaryDirectory
            .appendingPathComponent("LibraryStoreScanTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        // 夹具（均带内容，保证 fileSize > 0）：根 song.mp3 + 嵌套一层 album/track01.wav；notes.txt 为白名单诱饵。
        try "mp3-content".write(to: tempDir.appendingPathComponent("song.mp3"), atomically: true, encoding: .utf8)
        let album = tempDir.appendingPathComponent("album", isDirectory: true)
        try fm.createDirectory(at: album, withIntermediateDirectories: true)
        try "wav-content".write(to: album.appendingPathComponent("track01.wav"), atomically: true, encoding: .utf8)
        try "not-audio".write(to: tempDir.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        store = nil
        try await super.tearDown()
    }

    /// scan 恰好返回 2 个白名单音频文件；relativePath 恰为 "song.mp3" / "album/track01.wav"（顺序无关）；
    /// fileName == lastPathComponent；两个音频夹具 fileSize > 0。
    func test_scanReturnsWhitelistedAudioFilesWithRelativePaths() async {
        store.libraryRootURL = tempDir

        let results = await store.scan()

        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(Set(results.map(\.relativePath)), ["song.mp3", "album/track01.wav"])
        for result in results {
            XCTAssertEqual(result.fileName, (result.relativePath as NSString).lastPathComponent)
            XCTAssertGreaterThan(result.fileSize, 0)
        }
    }
}
