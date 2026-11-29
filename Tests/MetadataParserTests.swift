import XCTest
@testable import CrateApp

/// 元数据解析器单元测试：fixture 字节在测试代码里手工构造（不依赖外部文件），
/// 覆盖 ID3v2.3/2.4 / UTF-16 编码 / WAV INFO / MP4 ilst / 畸形 box 回退 / 文件名回退。
final class MetadataParserTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MetadataParserTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        try await super.tearDown()
    }

    // MARK: - ID3v2

    /// ID3v2.4 头 + TIT2/TPE1/TALB/TYER（latin1；TALB 带尾部 NUL 验证剥离）→ 四字段相等。
    func test_id3v2_titleArtistAlbumYear() throws {
        let frames =
            id3v2Frame("TIT2", Data([0x00]) + Data("Test Title".utf8))
            + id3v2Frame("TPE1", Data([0x00]) + Data("Test Artist".utf8))
            + id3v2Frame("TALB", Data([0x00]) + Data("Test Album".utf8) + Data([0x00]))
            + id3v2Frame("TYER", Data([0x00]) + Data("1999".utf8))
        let fileURL = try writeTemp("tagged.mp3", id3v2Tag(frameData: frames))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "Test Title")
        XCTAssertEqual(meta.artist, "Test Artist")
        XCTAssertEqual(meta.album, "Test Album")
        XCTAssertEqual(meta.year, 1999)
    }

    /// TIT2 编码字节=1、UTF-16LE+BOM → title 正确解码。
    func test_id3v2_utf16Title() throws {
        let title = "Ünïcödé 标题"
        var utf16LE = Data()
        for unit in title.utf16 {
            utf16LE.append(UInt8(unit & 0xFF))
            utf16LE.append(UInt8((unit >> 8) & 0xFF))
        }
        let payload = Data([0x01, 0xFF, 0xFE]) + utf16LE
        let fileURL = try writeTemp("utf16.mp3", id3v2Tag(frameData: id3v2Frame("TIT2", payload)))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, title)
    }

    /// ID3v2.3：帧大小为 plain 32-bit BE（非 syncsafe）→ TIT2 正确解码、不触发回退。
    /// 字节按规格逐字手工转录（26B = 头 10B + TIT2 帧 16B），不经过 v2.4 构造器。
    func test_id3v23_plainFrameSize() throws {
        let header = Data([
            0x49, 0x44, 0x33,   // "ID3"
            0x03, 0x00,         // major version = 3, revision = 0
            0x00,               // flags
            0x00, 0x00, 0x00, 0x10 // syncsafe tag size = 16
        ])
        let frame = Data([
            0x54, 0x49, 0x54, 0x32,  // "TIT2"
            0x00, 0x00, 0x00, 0x06,  // plain 32-bit BE size = 6
            0x00, 0x00,              // flags
            0x00,                    // encoding = latin1
            0x48, 0x65, 0x6C, 0x6C, 0x6F, // "Hello"
        ])
        let fileURL = try writeTemp("Any - Name.mp3", header + frame)

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "Hello") // 若误回退文件名会是 "Name"
        XCTAssertNil(meta.artist)
    }

    // MARK: - WAV INFO

    /// RIFF+fmt+LIST/INFO(INAM/IART/IPRD/ICRD) → 字段相等（INAM 带尾 NUL、IPRD 带首尾空格，验证剥离+trim）。
    func test_wav_infoChunks() throws {
        let fileURL = try writeTemp("info.wav", wavFixture())

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "Wav Title")
        XCTAssertEqual(meta.artist, "Wav Artist")
        XCTAssertEqual(meta.album, "Wav Album")
        XCTAssertEqual(meta.year, 2004)
    }

    // MARK: - MP4 ilst

    /// 手工拼 moov>udta>meta>ilst(©nam/©ART/covr-JPEG) → title/artist/coverArtData 非空且匹配。
    func test_mp4_ilst_atoms() throws {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46,
                         0x00, 0x01, 0xFF, 0xD9])
        let fileURL = try writeTemp("art.m4a", mp4Fixture(jpeg: jpeg))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "Mp4 Title")
        XCTAssertEqual(meta.artist, "Mp4 Artist")
        XCTAssertEqual(meta.coverArtData, jpeg)
    }

    /// 畸形 64-bit box：size==1 + largesize 高位被置 1（be64 回绕为负 Int）
    /// → 解析必须及时完成、不得死循环/越界崩溃，回退文件名启发式。
    func test_mp4_largesizeHighBitSet_fallback() throws {
        let fileURL = try writeTemp("untagged.m4a",
                                    be32(1) + Data("moov".utf8)
                                    + Data([0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
                                    + Data(repeating: 0, count: 8))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "untagged")
        XCTAssertNil(meta.artist)
    }

    /// 畸形 64-bit box：size==1 + largesize 越界（2^32 > 剩余缓冲，offset 0，无回绕）。
    /// 覆盖修复后 guard 上界路径；注意它并非溢出类的回归测试——修复前同样会被
    /// 既有的 `contentEnd <= end` 拒绝、结果相同；Int 溢出类由
    /// test_mp4_largesizeOverflowAtNonZeroOffset_fallback 覆盖。
    func test_mp4_largesizeOversized_fallback() throws {
        let fileURL = try writeTemp("untagged2.m4a",
                                    be32(1) + Data("moov".utf8)
                                    + Data([0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
                                    + Data(repeating: 0, count: 8))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "untagged2")
        XCTAssertNil(meta.artist)
    }

    /// 畸形 64-bit box（真回归测试）：先用 size=16 的 dummy box 把遍历推进到
    /// 非零 offset 16，再在 offset 16 放 size==1 + largesize = 2^63−1（正数、无回绕）。
    /// 修复前：`contentEnd = 16 + (2^63−1)` 溢出 Int（trap / 回绕致倒走）→ 崩溃或死循环；
    /// 修复后：guard 上界 `(2^63−1) > (32−16)` 拒绝 → break → 文件名回退。
    /// 及时完成本身即断言之一（挂起/崩溃会让套件失败）。
    func test_mp4_largesizeOverflowAtNonZeroOffset_fallback() throws {
        let fileURL = try writeTemp("untagged3.m4a", Data([
            // dummy box（size = 16）：遍历推进到 offset 16
            0x00, 0x00, 0x00, 0x10,
            0x6A, 0x75, 0x6E, 0x6B,             // "junk"
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            // offset 16 的畸形 box：size==1 + largesize = 2^63−1
            0x00, 0x00, 0x00, 0x01,
            0x6D, 0x6F, 0x6F, 0x76,             // "moov"
            0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        ]))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "untagged3")
        XCTAssertNil(meta.artist)
    }

    // MARK: - 文件名回退

    /// "Artist - Title.mp3"（无 ID3v2 tag）→ artist="Artist", title="Title"。
    func test_filenameFallback_withDash() throws {
        let fileURL = try writeTemp("Artist - Title.mp3", Data("no id3 tag here".utf8))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.artist, "Artist")
        XCTAssertEqual(meta.title, "Title")
    }

    /// "track01.wav"（无 LIST/INFO）→ title="track01", artist=nil。
    func test_filenameFallback_noDash() throws {
        let fileURL = try writeTemp("track01.wav", Data("garbage".utf8))

        let meta = MetadataParser.parse(fileURL: fileURL)

        XCTAssertEqual(meta.title, "track01")
        XCTAssertNil(meta.artist)
    }

    // MARK: - Fixture 构造

    private func writeTemp(_ name: String, _ data: Data) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    // MARK: ID3v2.4

    private func syncsafeBytes(_ n: Int) -> [UInt8] {
        [UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)]
    }

    /// ID3v2.4 帧：4 字符 ID + syncsafe 7-bit size + 2B flags + payload。
    private func id3v2Frame(_ id: String, _ payload: Data) -> Data {
        var d = Data(id.utf8)
        d.append(contentsOf: syncsafeBytes(payload.count))
        d.append(contentsOf: [0x00, 0x00])
        d.append(payload)
        return d
    }

    /// ID3v2.4 tag：`ID3` + major(4) + revision(0) + flags(0) + syncsafe tag size + frames。
    private func id3v2Tag(frameData: Data) -> Data {
        Data("ID3".utf8) + [0x04, 0x00, 0x00] + Data(syncsafeBytes(frameData.count)) + frameData
    }

    // MARK: RIFF/WAVE

    private func le32(_ v: Int32) -> Data {
        var x = v.littleEndian
        return withUnsafeBytes(of: &x) { Data($0) }
    }

    /// RIFF 块：ID(4) + size(4 LE) + payload（奇数 size 补一个 NUL 保持 2 字节对齐）。
    private func wavChunk(_ id: String, _ payload: Data) -> Data {
        var d = Data(id.utf8)
        d.append(le32(Int32(payload.count)))
        d.append(payload)
        if payload.count % 2 == 1 {
            d.append(0)
        }
        return d
    }

    private func wavFixture() -> Data {
        // fmt 块（PCM mono 44.1kHz 16bit）：解析器不读它，仅为 RIFF 结构完整。
        let fmt = Data([
            1, 0,             // audioFormat = PCM
            1, 0,             // channels
            44, 0x10, 0x00, 0x00, // sampleRate = 44100
            0x44, 0xAC, 0x01, 0x00, // byteRate = 88200
            2, 0,             // blockAlign
            16, 0,            // bitsPerSample
        ])
        let info =
            wavChunk("INAM", Data("Wav Title\0".utf8))
            + wavChunk("IART", Data("Wav Artist".utf8))
            + wavChunk("IPRD", Data("  Wav Album ".utf8))
            + wavChunk("ICRD", Data("2004\0".utf8))
        let list = wavChunk("LIST", Data("INFO".utf8) + info)
        let body = Data("WAVE".utf8) + wavChunk("fmt ", fmt) + list + wavChunk("data", Data(repeating: 0, count: 4))
        return Data("RIFF".utf8) + le32(Int32(body.count)) + body
    }

    // MARK: MP4/M4A

    private func be32(_ v: UInt32) -> Data {
        var x = v.bigEndian
        return withUnsafeBytes(of: &x) { Data($0) }
    }

    /// MP4 box：size(4 BE) + type(4，latin1 字节) + payload。
    private func mp4Box(_ type: String, _ payload: Data) -> Data {
        var d = be32(UInt32(payload.count + 8))
        d.append(type.data(using: .isoLatin1)!)
        d.append(payload)
        return d
    }

    /// ilst 原子的 data box：version(1) + flags(3) + format(4 BE) + payload。
    private func mp4DataBox(version: UInt8, format: UInt32, _ payload: Data) -> Data {
        var content = Data([version, 0x00, 0x00, 0x00])
        content.append(be32(format))
        content.append(payload)
        return mp4Box("data", content)
    }

    private func mp4Fixture(jpeg: Data) -> Data {
        let nam = mp4Box("©nam", mp4DataBox(version: 0, format: 1, Data("Mp4 Title".utf8)))
        let art = mp4Box("©ART", mp4DataBox(version: 0, format: 1, Data("Mp4 Artist".utf8)))
        let covr = mp4Box("covr", mp4DataBox(version: 1, format: 13, jpeg))
        let ilst = mp4Box("ilst", nam + art + covr)
        let meta = mp4Box("meta", Data([0x00, 0x00, 0x00, 0x00]) + ilst) // FullBox：4B version/flags
        let udta = mp4Box("udta", meta)
        let moov = mp4Box("moov", udta)
        let ftyp = mp4Box("ftyp", Data("M4A ".utf8) + be32(0) + Data("M4A isom".utf8))
        return ftyp + moov
    }
}
