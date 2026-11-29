import AVFoundation
import CoreMedia
import Foundation

/// 单个音频文件的元数据解析结果。全部字段可选；解析永不 throw。
struct ParsedMetadata: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var year: Int?
    var genre: String?
    var duration: TimeInterval?
    var coverArtData: Data?
}

/// 元数据解析入口：按小写扩展名选格式解析器；全部解析失败 → FilenameHeuristic 回退。
/// duration 统一经 AVAsset 获取（legacy 同步 API，仅本地文件；调用方负责移出主线程）。
/// 永不 throw：任何失败都回退到 URL 的文件名启发式。
enum MetadataParser {

    /// 解析 fileURL 的元数据。
    static func parse(fileURL: URL) -> ParsedMetadata {
        var metadata = parseByExtension(fileURL: fileURL)
        if hasNoExtractedFields(metadata) {
            metadata = FilenameHeuristic.parse(fileName: fileURL.lastPathComponent)
        }
        metadata.duration = duration(of: fileURL)
        return metadata
    }

    /// 按小写扩展名选解析器（扩展名 → 解析器映射自包含于此，不依赖 LibraryStore）。
    private static func parseByExtension(fileURL: URL) -> ParsedMetadata {
        switch fileURL.pathExtension.lowercased() {
        case "mp3":
            return ID3Parser.parse(fileURL: fileURL)
        case "wav":
            return WAVInfoParser.parse(fileURL: fileURL)
        case "m4a", "mp4":
            return MP4IlstParser.parse(fileURL: fileURL)
        default:
            return ParsedMetadata()
        }
    }

    /// 格式解析器未提取到任何字段（解析失败 / 无 tag）→ 触发文件名回退。
    private static func hasNoExtractedFields(_ metadata: ParsedMetadata) -> Bool {
        metadata.title == nil
            && metadata.artist == nil
            && metadata.album == nil
            && metadata.year == nil
            && metadata.genre == nil
            && metadata.coverArtData == nil
    }

    /// duration 用 legacy 同步 AVURLAsset(url:) + .duration（仅本地文件，R10）。
    /// 无效 / 不可确定 / 非正时长 → nil。
    private static func duration(of url: URL) -> TimeInterval? {
        let time = AVURLAsset(url: url).duration
        guard time.isNumeric else { return nil }
        let seconds = time.seconds
        guard seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }
}
