import XCTest
@testable import CrateApp

/// ImportService 结构保留 + 进度 + 错误路径覆盖（临时 libraryRoot + 真实小夹具文件）。
/// 内容字节相等是断言核心；WAV/MP3 头部字节内容任意（结构测试不解析内容）。
@MainActor
final class ImportServiceTests: XCTestCase {

    private var libraryRoot: URL!
    private var sourceRoot: URL!

    override func setUp() async throws {
        try await super.setUp()
        let fm = FileManager.default
        libraryRoot = fm.temporaryDirectory
            .appendingPathComponent("ImportServiceTests-root-\(UUID().uuidString)", isDirectory: true)
        sourceRoot = fm.temporaryDirectory
            .appendingPathComponent("ImportServiceTests-src-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let libraryRoot {
            try? FileManager.default.removeItem(at: libraryRoot)
        }
        if let sourceRoot {
            try? FileManager.default.removeItem(at: sourceRoot)
        }
        libraryRoot = nil
        sourceRoot = nil
        try await super.tearDown()
    }

    /// 进度事件记录（元组不可直接进 XCTAssertEqual，用 Equatable 结构体）。
    private struct ProgressEvent: Equatable {
        let done: Int
        let total: Int
    }

    /// 源 dir/{a.wav, sub/b.mp3} + 散文件 c.m4a → libraryRoot 下结构一致（文件夹以自身名字落库），内容字节相等。
    func test_importPreservesFolderStructure() async throws {
        let dir = sourceRoot.appendingPathComponent("dir", isDirectory: true)
        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let aData = Data("wav-bytes-a".utf8)
        let bData = Data("mp3-bytes-b".utf8)
        let cData = Data("m4a-bytes-c".utf8)
        try aData.write(to: dir.appendingPathComponent("a.wav"))
        try bData.write(to: sub.appendingPathComponent("b.mp3"))
        let loose = sourceRoot.appendingPathComponent("c.m4a")
        try cData.write(to: loose)
        // 白名单外的文件：文件夹内 + 散文件（应被跳过，ruling 2）
        try Data("skip-me".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        try Data("skip-me-too".utf8).write(to: sourceRoot.appendingPathComponent("cover.png"))

        let service = ImportService(libraryRoot: libraryRoot)
        try await service.importFiles(at: [dir, loose, sourceRoot.appendingPathComponent("cover.png")])

        // 结构一致：dir/a.wav、dir/sub/b.mp3 在库内以 dir/ 为前缀；散文件在库根
        let aDest = libraryRoot.appendingPathComponent("dir/a.wav")
        let bDest = libraryRoot.appendingPathComponent("dir/sub/b.mp3")
        let cDest = libraryRoot.appendingPathComponent("c.m4a")
        XCTAssertEqual(try Data(contentsOf: aDest), aData)
        XCTAssertEqual(try Data(contentsOf: bDest), bData)
        XCTAssertEqual(try Data(contentsOf: cDest), cData)
        // 非音频文件未入库
        XCTAssertFalse(FileManager.default.fileExists(atPath: libraryRoot.appendingPathComponent("dir/notes.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cDest.deletingLastPathComponent().appendingPathComponent("cover.png").path))
    }

    /// 进度回调逐文件触发：2 个文件 → (1,2) 然后 (2,2)，total = 预先枚举出的白名单音频数。
    func test_importReportsPerFileProgress() async throws {
        let data1 = Data("one".utf8)
        let data2 = Data("two".utf8)
        let d = sourceRoot.appendingPathComponent("d.m4a")
        let e = sourceRoot.appendingPathComponent("e.mp3")
        try data1.write(to: d)
        try data2.write(to: e)
        // 混入一个非音频：total 不应计入它（total = 2 而不是 3）
        let f = sourceRoot.appendingPathComponent("f.txt")
        try Data("three".utf8).write(to: f)

        let service = ImportService(libraryRoot: libraryRoot)
        var events: [ProgressEvent] = []
        service.onImportProgress = { done, total in
            events.append(ProgressEvent(done: done, total: total))
        }
        try await service.importFiles(at: [d, e, f])

        XCTAssertEqual(events, [ProgressEvent(done: 1, total: 2), ProgressEvent(done: 2, total: 2)])
        XCTAssertEqual(try Data(contentsOf: libraryRoot.appendingPathComponent("d.m4a")), data1)
        XCTAssertEqual(try Data(contentsOf: libraryRoot.appendingPathComponent("e.mp3")), data2)
    }

    /// Review Focus #3 本地近似：>100MB 单文件导入，进度回调正常（(0→1, 1)），字节量与首尾内容一致。
    /// （UI 响应性本身无法在无交互的自动化环境验证——见 task-6-report。）
    func test_importLargeFileProgressAndIntegrity() async throws {
        let size = 128 * 1024 * 1024 // 128MB
        let pattern = Data(repeating: 0x5A, count: size)
        let big = sourceRoot.appendingPathComponent("big.wav")
        try pattern.write(to: big)

        let service = ImportService(libraryRoot: libraryRoot)
        var events: [ProgressEvent] = []
        service.onImportProgress = { done, total in
            events.append(ProgressEvent(done: done, total: total))
        }
        let start = Date()
        try await service.importFiles(at: [big])
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(events, [ProgressEvent(done: 1, total: 1)])
        let dest = libraryRoot.appendingPathComponent("big.wav")
        let destData = try Data(contentsOf: dest)
        XCTAssertEqual(destData.count, size)
        XCTAssertEqual(destData.first, 0x5A)
        XCTAssertEqual(destData.last, 0x5A)
        // 本地 SSD 上 128MB 复制应秒级完成；放宽到 60s 仅作防挂死保护
        XCTAssertLessThan(elapsed, 60)
    }

    /// Review Focus #5 错误路径近似：目标路径被普通文件占位（同相对路径无法建目录）→ importFiles 抛错（不静默）。
    func test_importFailsWhenDestinationBlocked() async throws {
        let dir = sourceRoot.appendingPathComponent("album", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("mp3".utf8).write(to: dir.appendingPathComponent("a.mp3"))
        // 库内已有同名的普通文件占位 album/ → 建 album/ 子目录必然失败
        try Data("blocker".utf8).write(to: libraryRoot.appendingPathComponent("album"))

        let service = ImportService(libraryRoot: libraryRoot)
        await assertThrowsAsync {
            try await service.importFiles(at: [dir])
        }
    }

    /// Fix round 1：覆盖 = atomic overwrite——目标已有不同旧内容时，导入后目标字节 == 源字节
    ///（断言实际字节相等，非仅大小）。
    ///（失败路径——复制成功但原子替换失败时原文件完好——无法在真实 FS 上稳定模拟，见 task-6-report。）
    func test_importOverwritesExistingFile() async throws {
        let dir = sourceRoot.appendingPathComponent("Mix", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let newData = Data("NEW-BYTES-0123456789-abcdefghijklmnop".utf8)
        let source = dir.appendingPathComponent("Song.mp3")
        try newData.write(to: source)
        // 模拟上次导入留下的旧文件（内容不同）
        let destination = libraryRoot.appendingPathComponent("Mix/Song.mp3")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("OLD-BYTES".utf8).write(to: destination)

        let service = ImportService(libraryRoot: libraryRoot)
        try await service.importFiles(at: [dir])

        XCTAssertEqual(try Data(contentsOf: destination), newData)
    }

    private func assertThrowsAsync(
        _ expression: () async throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await expression()
            XCTFail("Expected error was not thrown", file: file, line: line)
        } catch {
            // 期望路径：抛出
        }
    }
}
