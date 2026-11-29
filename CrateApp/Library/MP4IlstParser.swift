import Foundation

/// MP4/M4A ilst 解析器：box 树 moov > udta > meta > ilst，
/// 原子 ©nam(title) ©ART(artist) ©alb(album) ©day(year) covr(封面)。
/// box 布局：size(4 BE) + type(4)；size==1 时 size 在后续 8 字节（64-bit）。
/// meta 是 FullBox：4B version/flags 之后才是子原子。
/// covr 的 data box payload：version(1B) + flags(3B) + format(4B BE, 13=JPEG / 14=PNG) + 图像字节。
/// 无 ilst 或无可识别原子 → 全 nil 结果（由调用方决定文件名回退）。
enum MP4IlstParser {

    static func parse(fileURL: URL) -> ParsedMetadata {
        guard let data = try? Data(contentsOf: fileURL) else { return ParsedMetadata() }

        guard let moov = Self.boxes(data, start: 0, end: data.count).first(where: { $0.type == "moov" }) else {
            return ParsedMetadata()
        }
        guard let udta = Self.boxes(data, start: moov.headerEnd, end: moov.end).first(where: { $0.type == "udta" }) else {
            return ParsedMetadata()
        }
        guard let meta = Self.boxes(data, start: udta.headerEnd, end: udta.end).first(where: { $0.type == "meta" }) else {
            return ParsedMetadata()
        }
        // meta 是 FullBox：跳过 4B version/flags 再枚举子原子。
        guard let ilst = Self.boxes(data, start: meta.headerEnd + 4, end: meta.end).first(where: { $0.type == "ilst" }) else {
            return ParsedMetadata()
        }

        var metadata = ParsedMetadata()
        for atom in Self.boxes(data, start: ilst.headerEnd, end: ilst.end) {
            switch atom.type {
            case "©nam": metadata.title = Self.atomText(data, atom)
            case "©ART": metadata.artist = Self.atomText(data, atom)
            case "©alb": metadata.album = Self.atomText(data, atom)
            case "©day": metadata.year = Self.parseYear(Self.atomText(data, atom) ?? "")
            case "covr": metadata.coverArtData = Self.atomImage(data, atom)
            default: break
            }
        }
        return metadata
    }

    private struct Box {
        let type: String
        /// 内容（payload）起始偏移，不含 8/16 字节头。
        let headerEnd: Int
        /// 内容（payload）结束偏移（不含）。
        let end: Int
    }

    /// 在 [start, end) 内顺序枚举顶层 box；布局异常处停止（返回已解析部分）。
    private static func boxes(_ data: Data, start: Int, end: Int) -> [Box] {
        var result: [Box] = []
        var offset = start
        while offset + 8 <= end {
            guard let size = Self.be32(data, at: offset) else { break }
            let type = String(data: data.subdata(in: offset + 4..<offset + 8), encoding: .isoLatin1) ?? ""
            let contentStart: Int
            let contentEnd: Int
            if size == 1 {
                // 64-bit largesize 紧随头后。
                // 防畸形值：高位被置 1 时 be64 回绕为负 Int、超大值越界——
                // 二者都会让 contentEnd 非法并使 offset 回退（死循环 / 越界崩溃），
                // 故在此统一拒绝，停止枚举（返回空结果 → 调用方文件名回退）。
                guard offset + 16 <= end, let largesize = Self.be64(data, at: offset + 8) else { break }
                guard largesize >= 8, largesize <= (end - offset) else { break }
                contentStart = offset + 16
                contentEnd = offset + Int(largesize)
            } else {
                guard size >= 8 else { break }
                contentStart = offset + 8
                contentEnd = offset + size
            }
            guard contentEnd <= end else { break }
            result.append(Box(type: type, headerEnd: contentStart, end: contentEnd))
            offset = contentEnd
        }
        return result
    }

    /// 原子内的 data box 文本（format 1 = UTF-8）。
    private static func atomText(_ data: Data, _ atom: Box) -> String? {
        guard let dataBox = Self.dataBox(data, atom),
              dataBox.headerEnd + 8 <= dataBox.end else {
            return nil
        }
        // data box payload：version(1) + flags(3) + format(4 BE) + 文本
        guard Self.be32(data, at: dataBox.headerEnd + 4) == 1 else { return nil }
        let textStart = dataBox.headerEnd + 8
        return String(data: data.subdata(in: textStart..<dataBox.end), encoding: .utf8)
    }

    /// covr 原子：data box payload = version(1) + flags(3) + format(4 BE, 13=JPEG / 14=PNG) + 图像字节。
    private static func atomImage(_ data: Data, _ atom: Box) -> Data? {
        guard let dataBox = Self.dataBox(data, atom),
              dataBox.headerEnd + 8 <= dataBox.end else {
            return nil
        }
        let format = Self.be32(data, at: dataBox.headerEnd + 4)
        guard format == 13 || format == 14 else { return nil }
        return data.subdata(in: dataBox.headerEnd + 8..<dataBox.end)
    }

    /// 原子内的 "data" 子 box（ilst 原子的标准承载结构）。
    private static func dataBox(_ data: Data, _ atom: Box) -> Box? {
        Self.boxes(data, start: atom.headerEnd, end: atom.end).first(where: { $0.type == "data" })
    }

    /// 年份：取前 4 位数字（兼容 "2026" / "2026-05" 等）。
    private static func parseYear(_ text: String) -> Int? {
        guard text.count >= 4 else { return nil }
        let digits = text.prefix(4)
        guard digits.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// 32-bit 大端整数。
    private static func be32(_ data: Data, at offset: Int) -> Int? {
        guard offset + 4 <= data.count else { return nil }
        let b = data.subdata(in: offset..<offset + 4)
        return Int(b[0]) << 24 | Int(b[1]) << 16 | Int(b[2]) << 8 | Int(b[3])
    }

    /// 64-bit 大端整数。
    private static func be64(_ data: Data, at offset: Int) -> Int? {
        guard offset + 8 <= data.count else { return nil }
        let b = data.subdata(in: offset..<offset + 8)
        var value = 0
        for byte in b {
            value = value << 8 | Int(byte)
        }
        return value
    }
}
