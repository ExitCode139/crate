import XCTest
@testable import CrateApp

/// ReplayGainAnalyzer.analyze 文件测量测试（T12，R8：3 例，FAIL→PASS）：
/// - 已知正弦电平（440Hz amplitude 0.5，1s / 44.1kHz / 16bit mono → 理论
///   20·log10(0.5/√2) ≈ -9.03，容差 ±0.5）；
/// - 静音文件（零幅 PCM）→ -Double.infinity；
/// - 不可读文件（非音频字节写 .wav）→ throws（AVAudioFile init 失败）。
///
/// analyze 是 async + 纯文件 I/O（FileManager 临时目录），不需要 Core Data 栈；
/// 测试方法 async（analyze 是 async）。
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
}
