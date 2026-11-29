import Foundation

/// RIFF/WAVE LIST/INFO 解析器：子块 INAM(title) IART(artist) IPRD(album) ICRD(year)。
/// 只读 LIST/INFO 文本块；不解析 fmt（duration 统一走 AVAsset）。
/// 非 RIFF/WAVE、无 LIST/INFO 或解析失败 → 全 nil 结果（由调用方决定文件名回退）。
/// 块布局：chunkID(4) + size(4 LE) + data；LIST payload 以 "INFO" 开头，后跟同布局子块。
/// 文本值剥离尾部 NUL 并 trim。
enum WAVInfoParser {

    static func parse(fileURL: URL) -> ParsedMetadata {
        guard let data = try? Data(contentsOf: fileURL) else { return ParsedMetadata() }
        // 头： "RIFF" + size(4 LE, 不信任) + "WAVE"
        guard data.count >= 12,
              data.starts(with: Array("RIFF".utf8)),
              data.subdata(in: 8..<12) == Data("WAVE".utf8) else {
            return ParsedMetadata()
        }
        var metadata = ParsedMetadata()
        var offset = 12
        while offset + 8 <= data.count {
            let id = Self.chunkID(data, at: offset) ?? ""
            guard let size = Self.le32(data, at: offset + 4), size >= 0 else { break }
            let bodyStart = offset + 8
            guard bodyStart + size <= data.count else { break }
            if id == "LIST" {
                Self.applyInfoList(data, bodyStart: bodyStart, size: size, to: &metadata)
            }
            offset = bodyStart + size + (size % 2) // 块按 2 字节对齐
        }
        return metadata
    }

    /// LIST payload：form type(4, 须为 "INFO") + 文本子块（与顶层块同布局）。
    private static func applyInfoList(_ data: Data, bodyStart: Int, size: Int, to metadata: inout ParsedMetadata) {
        guard size >= 4, Self.chunkID(data, at: bodyStart) == "INFO" else { return }
        let end = bodyStart + size
        var offset = bodyStart + 4
        while offset + 8 <= end {
            let id = Self.chunkID(data, at: offset) ?? ""
            guard let subSize = Self.le32(data, at: offset + 4), subSize >= 0,
                  offset + 8 + subSize <= end else {
                break
            }
            if let text = Self.textValue(data, start: offset + 8, length: subSize) {
                switch id {
                case "INAM": metadata.title = text
                case "IART": metadata.artist = text
                case "IPRD": metadata.album = text
                case "ICRD": metadata.year = Self.parseYear(text)
                default: break
                }
            }
            offset += 8 + subSize + (subSize % 2)
        }
    }

    /// 文本子块值：剥离尾部 NUL 并 trim；为空 → nil（字段视为未设置）。
    private static func textValue(_ data: Data, start: Int, length: Int) -> String? {
        guard length > 0 else { return nil }
        var body = data.subdata(in: start..<start + length)
        while let last = body.last, last == 0 {
            body.removeLast()
        }
        guard let text = String(data: body, encoding: .isoLatin1) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 年份：取前 4 位数字（兼容 "2004" / "2004-05-01" 等）。
    private static func parseYear(_ text: String) -> Int? {
        guard text.count >= 4 else { return nil }
        let digits = text.prefix(4)
        guard digits.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// 块 ID：4 字节 ASCII。
    private static func chunkID(_ data: Data, at offset: Int) -> String? {
        guard offset + 4 <= data.count else { return nil }
        return String(data: data.subdata(in: offset..<offset + 4), encoding: .ascii)
    }

    /// 32-bit 小端整数。
    private static func le32(_ data: Data, at offset: Int) -> Int? {
        guard offset + 4 <= data.count else { return nil }
        let b = data.subdata(in: offset..<offset + 4)
        return Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
    }
}
