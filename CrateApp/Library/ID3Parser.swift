import Foundation

/// ID3v2.3/2.4 解析器：tag 头 `ID3` + syncsafe size；文本帧
/// TIT2(title) TPE1(artist) TALB(album) TYER/TDRC(year) TCON(genre)。
/// 只解析 v2（不做 ID3v1）：无 v2 tag 或解析失败 → 全 nil 结果（由调用方决定文件名回退）。
/// 编码字节只实现 0=latin1、1=UTF-16（带 BOM）；其他编码值 → 该帧按无文本跳过（永不 throw）。
/// v2.3 帧大小是 plain 32-bit BE；v2.4 帧大小是 syncsafe 7-bit；tag 级大小两个版本都是 syncsafe。
/// 忽略帧头 flags（文本帧实际不会 unsynchronised）。
enum ID3Parser {

    static func parse(fileURL: URL) -> ParsedMetadata {
        guard let data = try? Data(contentsOf: fileURL) else { return ParsedMetadata() }
        guard let frames = frames(in: data) else { return ParsedMetadata() }

        var metadata = ParsedMetadata()
        var releaseYearText: String?
        var recordingDateText: String?
        for frame in frames {
            guard let text = decodeText(frame.payload) else { continue }
            switch frame.id {
            case "TIT2": metadata.title = text
            case "TPE1": metadata.artist = text
            case "TALB": metadata.album = text
            case "TCON": metadata.genre = text
            case "TYER": releaseYearText = text
            case "TDRC": recordingDateText = text
            default: break
            }
        }
        // 年份优先 TYER（发行年），回退 TDRC（录音日）。
        metadata.year = Self.parseYear(releaseYearText ?? recordingDateText ?? "")
        return metadata
    }

    private struct Frame {
        let id: String
        let payload: Data
    }

    /// 校验 tag 头并枚举帧；不是合法 v2.3/2.4 tag → nil。
    private static func frames(in data: Data) -> [Frame]? {
        // 头： "ID3"(3) + major version(1) + revision(1) + flags(1) + syncsafe tag size(4)
        guard data.count >= 10,
              data.starts(with: Array("ID3".utf8)),
              data[3] == 0x03 || data[3] == 0x04 else {
            return nil
        }
        let version = data[3]
        let tagSize = Self.syncsafe(data, at: 6)
        let end = min(10 + tagSize, data.count)
        var frames: [Frame] = []
        var offset = 10
        while offset + 10 <= end {
            // 帧：ID(4) + size(4) + flags(2, 忽略) + payload
            let idBytes = data.subdata(in: offset..<offset + 4)
            guard let id = String(data: idBytes, encoding: .ascii),
                  id.allSatisfy({ char in
                      guard let value = char.asciiValue else { return false }
                      return (0x21...0x7E).contains(value)
                  }) else {
                break
            }
            let size = version == 4
                ? Self.syncsafe(data, at: offset + 4)
                : Self.plain32(data, at: offset + 4)
            let payloadStart = offset + 10
            guard size >= 0, payloadStart + size <= end else { break }
            frames.append(Frame(id: id, payload: data.subdata(in: payloadStart..<payloadStart + size)))
            offset = payloadStart + size
        }
        return frames
    }

    /// 解码帧文本：编码字节 0=latin1、1=UTF-16(带 BOM)；其他 → nil。
    /// 剥离尾部 NUL 后若为空 → nil（字段视为未设置）。
    private static func decodeText(_ payload: Data) -> String? {
        guard let encodingByte = payload.first else { return nil }
        let body = Data(payload.dropFirst())
        guard !body.isEmpty else { return nil }
        let text: String?
        switch encodingByte {
        case 0:
            text = String(data: body, encoding: .isoLatin1)
        case 1:
            text = String(data: body, encoding: .utf16)
        default:
            return nil
        }
        guard let decoded = text else { return nil }
        var result = decoded
        while result.hasSuffix("\0") {
            result.removeLast()
        }
        return result.isEmpty ? nil : result
    }

    /// 年份：取前 4 位数字（兼容 "1999" / "1999-05-01" 等）。
    private static func parseYear(_ text: String) -> Int? {
        guard text.count >= 4 else { return nil }
        let digits = text.prefix(4)
        guard digits.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// syncsafe 7-bit 整数（每字节高位置 0），MSB 在前。
    private static func syncsafe(_ data: Data, at offset: Int) -> Int {
        let b = data.subdata(in: offset..<offset + 4)
        return (Int(b[0]) & 0x7F) << 21
            | (Int(b[1]) & 0x7F) << 14
            | (Int(b[2]) & 0x7F) << 7
            | (Int(b[3]) & 0x7F)
    }

    /// plain 32-bit 大端整数（v2.3 帧大小）。
    private static func plain32(_ data: Data, at offset: Int) -> Int {
        let b = data.subdata(in: offset..<offset + 4)
        return Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
    }
}
