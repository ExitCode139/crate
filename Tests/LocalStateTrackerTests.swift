import XCTest
import CoreData
@testable import CrateApp

/// LocalStateTracker 测试（T8 裁决 R13 钉死 5 例，FAIL→PASS）：
/// (1)–(4) classify 纯函数 4 规则（R3）——无 iCloud 可构造（UbiquitousProbe 值类型快照；
///         本 SDK 的 URLResourceValues 属性 get-only，brief 的 resourceValues 入参形态不可用，
///         见 report Deviations）；
/// (5) state(for:) URL 不存在 → (.missing, nil)，永不 throw（R3 gap）。
@MainActor
final class LocalStateTrackerTests: XCTestCase {

    private var controller: PersistenceController!
    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalStateTrackerTests-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - (1)–(4) classify 4 规则（R3）

    /// (1) 正在下载（ubiquitous + isDownloading）→ .downloading。
    func test_classify_downloading_isDownloading() {
        let probe = UbiquitousProbe(isUbiquitous: true, isDownloading: true, downloadStatus: .notDownloaded)
        XCTAssertEqual(LocalStateTracker.classify(probe: probe), .downloading)
    }

    /// (2) ubiquitous + 已下载 → .onDevice。
    func test_classify_ubiquitousDownloaded_isOnDevice() {
        let probe = UbiquitousProbe(isUbiquitous: true, isDownloading: false, downloadStatus: .downloaded)
        XCTAssertEqual(LocalStateTracker.classify(probe: probe), .onDevice)
    }

    /// (3) ubiquitous 云占位（未下载）→ .onDemand。
    func test_classify_ubiquitousCloudPlaceholder_isOnDemand() {
        let probe = UbiquitousProbe(isUbiquitous: true, isDownloading: false, downloadStatus: .notDownloaded)
        XCTAssertEqual(LocalStateTracker.classify(probe: probe), .onDemand)
    }

    /// (4) 非 ubiquitous 本地文件 → .onDevice（R3 gap 补规则）。
    func test_classify_nonUbiquitousLocalFile_isOnDevice() {
        let probe = UbiquitousProbe(isUbiquitous: false, isDownloading: false, downloadStatus: nil)
        XCTAssertEqual(LocalStateTracker.classify(probe: probe), .onDevice)
    }

    // MARK: - (5) state(for:) 不存在 URL → (.missing, nil)，永不 throw

    /// (5) 临时目录内不存在的 relativePath → (.missing, nil)；R3：state(for:) 永不 throw。
    func test_state_forMissingURL_returnsMissingNeverThrows() {
        let tracker = LocalStateTracker(mainContext: controller.mainContext, onStorageError: { _ in })
        tracker.setLibraryRootURL(tempDir)

        let result = tracker.state(for: "does-not-exist.m4a")

        XCTAssertEqual(result.state, .missing)
        XCTAssertNil(result.progress)
    }
}
