import XCTest
import CoreData
@testable import CrateApp

/// ReplayGainAnalyzer.analyze 文件测量测试（T12，R8：3 例，FAIL→PASS）：
/// - 已知正弦电平（440Hz amplitude 0.5，1s / 44.1kHz / 16bit mono → 理论
///   20·log10(0.5/√2) ≈ -9.03，容差 ±0.5）；
/// - 静音文件（零幅 PCM）→ -Double.infinity；
/// - 不可读文件（非音频字节写 .wav）→ throws（AVAudioFile init 失败）。
///
/// analyze 是 async + 纯文件 I/O（FileManager 临时目录），不需要 Core Data 栈；
/// 测试方法 async（analyze 是 async）。
@MainActor
final class ReplayGainAnalyzerTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplayGainAnalyzerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        try await super.tearDown()
    }

    private func writeWAV(_ data: Data, name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// 440Hz 正弦 amplitude 0.5（1s / 44.1kHz / 16bit mono）→ 实测 RMS dB ≈ -9.0（±0.5）。
    func test_analyzeKnownSineLevel() async throws {
        let url = try writeWAV(WAVFixtures.pcm(amplitude: 0.5, duration: 1), name: "sine05.wav")

        let db = try await ReplayGainAnalyzer.analyze(fileURL: url)

        XCTAssertEqual(db, -9.0, accuracy: 0.5)
    }

    /// 零幅 PCM → -Double.infinity（静音文件；钳到 +10 后仍静音，无实害）。
    func test_analyzeSilentFile() async throws {
        let url = try writeWAV(WAVFixtures.pcm(amplitude: 0, duration: 0.5), name: "silent.wav")

        let db = try await ReplayGainAnalyzer.analyze(fileURL: url)

        XCTAssertEqual(db, -Double.infinity)
    }

    /// 纯文本字节写 .wav → AVAudioFile 读不了 → analyze throws（错误绝不静默）。
    func test_analyzeUnreadableFileThrows() async throws {
        let url = try writeWAV(Data("this is not a wav file".utf8), name: "notaudio.wav")

        do {
            _ = try await ReplayGainAnalyzer.analyze(fileURL: url)
            XCTFail("analyze 应 throw（文件不可读）")
        } catch { }
    }

    // MARK: - T13 queueMissing 既有行为覆盖（R7，+2；T12 M2 转办）

    /// 真 fixture WAV 写回 → replayGainDB 非 nil（queueMissing 扫描 + analyze + 写回）。
    func test_queueMissingAnalyzesAndWritesBack() async throws {
        let controller = PersistenceController.makeTestingStack()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplayGainQueueTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // seed Track（localState=onDevice，replayGainDB=nil）+ 写真实 WAV fixture
        let track1 = Track(context: controller.mainContext)
        track1.id = "t1"
        track1.title = "Test"
        track1.fileName = "test.wav"
        track1.format = "wav"
        track1.fileSize = NSNumber(value: 1000)
        track1.localState = "onDevice"
        track1.relativePath = "test.wav"
        track1.addedAt = Date()
        try controller.mainContext.save()

        let wavData = WAVFixtures.pcm(amplitude: 0.5, duration: 0.5)
        try wavData.write(to: tempDir.appendingPathComponent("test.wav"))

        var storageErrors: [String] = []
        ReplayGainAnalyzer.queueMissing(
            context: controller.mainContext,
            root: tempDir,
            onStorageError: { message in storageErrors.append(message) }
        )

        // 有界轮询 ≤5s（queueMissing spawn Task，异步分析）
        var attempts = 0
        while attempts < 50 {
            try await Task.sleep(nanoseconds: 100_000_000)  // 100ms
            let request = NSFetchRequest<Track>(entityName: "Track")
            request.predicate = NSPredicate(format: "id == %@", "t1")
            if let fetched = (try? controller.mainContext.fetch(request))?.first,
               fetched.replayGainDB != nil {
                break  // 写回成功
            }
            attempts += 1
        }

        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", "t1")
        let fetchedTrack = (try? controller.mainContext.fetch(request))?.first
        XCTAssertNotNil(fetchedTrack?.replayGainDB, "queueMissing 应分析并写回 replayGainDB")
        XCTAssertTrue(storageErrors.isEmpty, "成功路径零 storageError")

        try? FileManager.default.removeItem(at: tempDir)
    }

    /// 缺文件跳过 → replayGainDB 仍 nil + onStorageError 零触发（queueMissing 容错）。
    func test_queueMissingSkipsMissingFile() async throws {
        let controller = PersistenceController.makeTestingStack()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReplayGainQueueTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // seed Track（localState=onDevice，replayGainDB=nil）但**不写实际文件**
        let track1 = Track(context: controller.mainContext)
        track1.id = "t1"
        track1.title = "Test"
        track1.fileName = "missing.wav"
        track1.format = "wav"
        track1.fileSize = NSNumber(value: 1000)
        track1.localState = "onDevice"
        track1.relativePath = "missing.wav"
        track1.addedAt = Date()
        try controller.mainContext.save()

        var storageErrors: [String] = []
        ReplayGainAnalyzer.queueMissing(
            context: controller.mainContext,
            root: tempDir,
            onStorageError: { message in storageErrors.append(message) }
        )

        // 有界轮询 ≤5s（queueMissing spawn Task，跳过缺文件）
        try await Task.sleep(nanoseconds: 500_000_000)  // 等 queue task 完成

        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", "t1")
        let fetchedTrack = (try? controller.mainContext.fetch(request))?.first
        XCTAssertNil(fetchedTrack?.replayGainDB, "缺文件 → replayGainDB 仍 nil（跳过）")
        XCTAssertTrue(storageErrors.isEmpty, "缺文件是 Logger.error，非 onStorageError surface")

        try? FileManager.default.removeItem(at: tempDir)
    }
}
