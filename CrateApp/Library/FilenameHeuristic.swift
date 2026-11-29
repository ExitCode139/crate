import Foundation

/// 文件名启发式（解析回退）：stem 含 " - " → 前段 artist / 后段 title（两端 trim 空白）；
/// 无 " - " → title = stem、artist = nil。
enum FilenameHeuristic {

    static func parse(fileName: String) -> ParsedMetadata {
        let stem = (fileName as NSString).deletingPathExtension
        var metadata = ParsedMetadata()
        if let range = stem.range(of: " - ") {
            let artist = stem[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let title = stem[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty { metadata.artist = artist }
            if !title.isEmpty { metadata.title = title }
        } else {
            metadata.title = stem
        }
        return metadata
    }
}
