import Foundation
import Combine

/// 曲库文件夹 + 扫描原语（纯文件系统层，不碰 Core Data——reconcile 结果落库是 Task 5 的事）。
///
/// 注意：startMonitoring/stopMonitoring/onLibraryChanged 暂未实现——brief 指定的
/// `FileManager.startMonitoringUbiquitousItemChanges(at:)` 在 iOS 26.2 SDK（Xcode 26.3）中已不存在，
/// 替代机制待 controller 裁决（见 task-3-report.md）。
@MainActor
final class LibraryStore: ObservableObject {

    enum LibraryError: Error, Equatable {
        /// iCloud Drive 不可用（未登录 iCloud / 无默认容器）。
        case icloudNotSignedIn
    }

    @Published var libraryRootURL: URL?

    private let fileManager = FileManager.default

    /// 音频扩展名白名单（小写比较，`.MP3`/`.WAV` 不遗漏）：WAV/AAC/MP3 为主 + AVFoundation 原生支持的常见格式。
    static let audioExtensions: Set<String> = ["wav", "aiff", "aac", "m4a", "mp3", "flac", "alac"]

    /// 解析 iCloud Drive 默认容器下的 `Crate/`，不存在则创建；未登录 iCloud → throw `.icloudNotSignedIn`。
    func ensureLibraryFolder() throws -> URL {
        guard let containerURL = fileManager.url(forUbiquityContainerIdentifier: nil) else {
            throw LibraryError.icloudNotSignedIn
        }
        let crateURL = containerURL.appendingPathComponent("Crate", isDirectory: true)
        try fileManager.createDirectory(at: crateURL, withIntermediateDirectories: true)
        libraryRootURL = crateURL
        return crateURL
    }

    /// 递归扫描库文件夹，返回白名单扩展名的音频文件。需先调用 ensureLibraryFolder()（无 root → []）。
    func scan() async -> [ScannedFile] {
        guard let root = libraryRootURL else { return [] }
        // enumerator 是阻塞同步调用：放到主 actor 之外执行，避免大曲库卡 UI。
        return await Task.detached(priority: .userInitiated) {
            Self.enumerateAudioFiles(under: root, fileManager: FileManager.default)
        }.value
    }

    /// 递归枚举 root 下的音频文件（白名单扩展名，仅常规文件）。
    nonisolated private static func enumerateAudioFiles(under root: URL, fileManager: FileManager) -> [ScannedFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var results: [ScannedFile] = []

        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: nil
        ) else { return results }

        for case let url as URL in enumerator {
            guard audioExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            results.append(ScannedFile(
                relativePath: Self.relativePath(of: url, to: root),
                fileName: url.lastPathComponent,
                fileSize: Int64(values.fileSize ?? 0),
                lastModified: values.contentModificationDate ?? .distantPast
            ))
        }

        return results
    }

    /// `url` 相对 `root` 的路径（如 "a/b.mp3"，与 Track.relativePath 同格式）。
    /// iOS 26 SDK 无 URL.path(relativeTo:)/URL.relative(to:)，用路径前缀剥离实现。
    nonisolated private static func relativePath(of url: URL, to root: URL) -> String {
        let file = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        if file.hasPrefix(base + "/") {
            return String(file.dropFirst(base.count + 1))
        }
        // enumerator 只产出 root 之下的 URL；兜底不应触发。
        return url.lastPathComponent
    }
}
