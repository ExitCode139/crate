import Foundation

/// 合成 RIFF/WAVE fixture 构造器（自 MetadataParserTests 提取，供 IndexerTests 复用——
/// 任务书要求测试夹具不重复字节）。
enum WAVFixtures {
    /// RIFF+fmt+LIST/INFO(INAM/IART/IPRD/ICRD) → 可被 WAVInfoParser 解析的 .wav 字节。
    /// 字段值原样写入（含 NUL/空格等怪值由调用方自行传入，验证解析器剥离/trim）。
    static func info(title: String, artist: String, album: String, year: String) -> Data {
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
            chunk("INAM", Data(title.utf8))
            + chunk("IART", Data(artist.utf8))
            + chunk("IPRD", Data(album.utf8))
            + chunk("ICRD", Data(year.utf8))
        let list = chunk("LIST", Data("INFO".utf8) + info)
        let body = Data("WAVE".utf8) + chunk("fmt ", fmt) + list + chunk("data", Data(repeating: 0, count: 4))
        return Data("RIFF".utf8) + le32(Int32(body.count)) + body
    }

    private static func le32(_ v: Int32) -> Data {
        var x = v.littleEndian
        return withUnsafeBytes(of: &x) { Data($0) }
    }

    /// RIFF 块：ID(4) + size(4 LE) + payload（奇数 size 补一个 NUL 保持 2 字节对齐）。
    private static func chunk(_ id: String, _ payload: Data) -> Data {
        var d = Data(id.utf8)
        d.append(le32(Int32(payload.count)))
        d.append(payload)
        if payload.count % 2 == 1 {
            d.append(0)
        }
        return d
    }
}
