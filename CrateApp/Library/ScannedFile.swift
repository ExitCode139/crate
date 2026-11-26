import Foundation

/// 一次扫描发现的音频文件（相对库根目录）。纯数据，无持久化。
struct ScannedFile: Equatable {
    /// 相对 `libraryRootURL` 的路径，如 "a/b.mp3"；与 Track.relativePath 同格式。
    let relativePath: String
    let fileName: String
    let fileSize: Int64
    let lastModified: Date
}
