import XCTest
@testable import CrateApp

/// PendingImports（App Group 导入队列交接协议）覆盖：
/// containerOverride 指向临时目录，模拟 App Group 容器（tearDown 复位 nil）。
final class PendingImportsTests: XCTestCase {

    private var container: URL!

    override func setUp() {
        super.setUp()
        let fm = FileManager.default
        container = fm.temporaryDirectory
            .appendingPathComponent("PendingImportsTests-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: container, withIntermediateDirectories: true)
        PendingImports.containerOverride = container
    }

    override func tearDown() {
        PendingImports.containerOverride = nil
        if let container {
            try? FileManager.default.removeItem(at: container)
        }
        container = nil
        super.tearDown()
    }

    /// add → pendingDirectory 出现该文件；takeAll → 返回移走后的 URL（内容不变）、pending 目录清空。
    /// 原源文件保持不动（add 是复制，不是移动——源可能属于别的 App）。
    func test_addThenTakeAllMovesFile() throws {
        let source = container.appendingPathComponent("source.mp3")
        try "fake-mp3-bytes".write(to: source, atomically: true, encoding: .utf8)

        try PendingImports.add(fileURL: source)

        let pending = PendingImports.pendingDirectory()
        let pendingFiles = try FileManager.default.contentsOfDirectory(
            at: pending, includingPropertiesForKeys: nil
        )
        XCTAssertEqual(pendingFiles.count, 1)

        let taken = PendingImports.takeAll()
        XCTAssertEqual(taken.count, 1)
        // takeAll 返回的是 staging 副本（同名），不是 pending 里的旧 URL
        XCTAssertEqual(taken[0].lastPathComponent, pendingFiles[0].lastPathComponent)
        XCTAssertFalse(taken[0].path.hasPrefix(pending.path))
        // 移走后的文件内容字节不变
        XCTAssertEqual(try String(contentsOf: taken[0], encoding: .utf8), "fake-mp3-bytes")
        // pending 目录已清空
        let remaining = try FileManager.default.contentsOfDirectory(
            at: pending, includingPropertiesForKeys: nil
        )
        XCTAssertTrue(remaining.isEmpty)
        // 原源文件仍在（复制语义）
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    /// 无待导入文件 → []。
    func test_takeAllEmptyReturnsEmpty() {
        // 先确保 pending 目录存在且为空
        let pending = PendingImports.pendingDirectory()
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
        XCTAssertEqual(PendingImports.takeAll(), [])
    }
}
