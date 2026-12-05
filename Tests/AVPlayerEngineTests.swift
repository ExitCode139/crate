import XCTest
import AVFoundation
@testable import CrateApp

/// AVPlayerEngine didFailToPlay 观察者测试（T13/R7，1 例）：
/// - 垃圾字节 .m4a → didFailToPlay → onError 含"播放失败"；XCTestExpectation ≤8s。
final class AVPlayerEngineTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AVPlayerEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        try await super.tearDown()
    }

    /// 垃圾字节写 .m4a → AVPlayerItem didFailToPlay → onError surface（R4：错误绝不静默）。
    func test_didFailToPlaySurfacesError() throws {
        let garbageURL = tempDir.appendingPathComponent("garbage.m4a")
        try Data("this is not a valid m4a file".utf8).write(to: garbageURL)

        let engine = AVPlayerEngine()
        var errorMessage: String?
        let expectation = XCTestExpectation(description: "onError called with 播放失败")

        engine.onError = { message in
            errorMessage = message
            expectation.fulfill()
        }

        engine.play(url: garbageURL)

        wait(for: [expectation], timeout: 8.0)

        XCTAssertNotNil(errorMessage, "onError should be called")
        XCTAssertTrue(errorMessage?.contains("播放失败") == true, "错误文案应含'播放失败'，实际：\(errorMessage ?? "nil")")
    }
}
