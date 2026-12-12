import Foundation
import Combine
import os

/// 曲库文件夹 + 扫描原语 + 变化监控（纯文件系统层，不碰 Core Data——落库归 Indexer）。
///
/// 监控机制（R12）：NSMetadataQuery 限定 libraryRootURL，事件驱动、不轮询；
/// brief 指定的 `FileManager.startMonitoringUbiquitousItemChanges(at:)` 在本 SDK（iOS 26.2 / Xcode 26.3）中不存在。
@MainActor
final class LibraryStore: ObservableObject {

    enum LibraryError: Error, Equatable {
        /// iCloud Drive 不可用（未登录 iCloud / 无默认容器）。
        case icloudNotSignedIn
        /// 本地曲库根不可用（Documents 目录解析失败；仅 -UITestSeed 播种路径可能触发）。
        case localLibraryRootUnavailable
        /// 种子目录不可用（Fix round B：非绝对路径 / 含 `..` 成分 / 不存在 / 非目录 / 无白名单音频）。
        case seedLibraryInvalid(String)
    }

    @Published var libraryRootURL: URL?

    private let fileManager = FileManager.default

    private nonisolated static let logger = Logger(subsystem: "com.example.crate", category: "LibraryStore")

    /// 音频扩展名白名单（小写比较，`.MP3`/`.WAV` 不遗漏）：WAV/AAC/MP3 为主 + AVFoundation 原生支持的常见格式。
    /// `nonisolated`：被非主线程的 `enumerateAudioFiles` 引用（不可变 + Sendable）。
    nonisolated static let audioExtensions: Set<String> = ["wav", "aiff", "aac", "m4a", "mp3", "flac", "alac"]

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

    /// 可测性钩子 B（自动化测试系统 Task 3）：以 app 容器内 `Documents/Crate-Test` 为曲库根
    /// （本地目录，不依赖 ubiquity 容器）。仅 AppModel 的 -UITestSeed 播种分支调用；
    /// 生产路径（ensureLibraryFolder）不受影响。
    func ensureLocalLibraryFolder() throws -> URL {
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            throw LibraryError.localLibraryRootUnavailable
        }
        let crateURL = documentsURL.appendingPathComponent("Crate-Test", isDirectory: true)
        try fileManager.createDirectory(at: crateURL, withIntermediateDirectories: true)
        libraryRootURL = crateURL
        return crateURL
    }

    /// 递归扫描库文件夹，返回白名单扩展名的音频文件。需先调用 ensureLibraryFolder()（无 root → []，记 warning）。
    func scan() async -> [ScannedFile] {
        guard let root = libraryRootURL else {
            Self.logger.warning("scan() 跳过：libraryRootURL 未设置（需先 ensureLibraryFolder）")
            return []
        }
        // enumerator 是阻塞同步调用：放到主 actor 之外执行，避免大曲库卡 UI。
        return await Task.detached(priority: .userInitiated) {
            Self.enumerateAudioFiles(under: root, fileManager: FileManager.default)
        }.value
    }

    /// 递归枚举 root 下的音频文件（白名单扩展名，仅常规文件）。
    /// 静默降级路径（enumerator 拿不到 / 单文件属性读取失败）记 os.Logger，不再无声吞掉。
    nonisolated private static func enumerateAudioFiles(under root: URL, fileManager: FileManager) -> [ScannedFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var results: [ScannedFile] = []

        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [],
            errorHandler: nil
        ) else {
            Self.logger.error("枚举失败，返回空列表：\(root.path, privacy: .public)")
            return results
        }

        var skippedUnreadable = 0
        for case let url as URL in enumerator {
            guard audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else {
                skippedUnreadable += 1
                continue
            }
            results.append(ScannedFile(
                relativePath: Self.relativePath(of: url, to: root),
                fileName: url.lastPathComponent,
                fileSize: Int64(values.fileSize ?? 0),
                lastModified: values.contentModificationDate ?? .distantPast
            ))
        }

        if skippedUnreadable > 0 {
            Self.logger.warning("scan 跳过 \(skippedUnreadable) 个无法读取属性的音频文件（under \(root.path, privacy: .public)）")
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

    // MARK: - 监控（R12：NSMetadataQuery，事件驱动，不轮询）

    /// 弱引用：AppModel 必须强持有 indexer，否则此处释放后监控空转。
    private weak var indexer: Indexer?
    private var metadataQuery: NSMetadataQuery?
    private var queryObserver: NSObjectProtocol?
    /// 重入保护：索引进行中收到的变化事件合并为一次随后的重跑——永不并发两个 index()。
    /// 唯一入口是 `triggerIndex()`（Fix I-1）：监控事件与启动静默重索引都走它。
    private var reindexInFlight = false
    private var reindexPending = false

    /// 启动曲库变化监控（需先设置 libraryRootURL）；重复调用先停后启。
    /// 每次 `.NSMetadataQueryDidUpdateNotification`（结果变化；本 iOS SDK 无 macOS 的 ResultChanged）→ 合并触发一次 `triggerIndex()`。
    func startMonitoring(indexer: Indexer) {
        stopMonitoring()
        self.indexer = indexer
        guard let root = libraryRootURL else {
            Self.logger.warning("startMonitoring 跳过：libraryRootURL 未设置")
            return
        }

        let query = NSMetadataQuery()
        // 限定库目录（scope 允许 file URL 或字符串路径，取 file URL）。
        query.searchScopes = [root]
        query.predicate = NSPredicate(value: true)
        // 本 SDK 的 NSMetadataQuery 没有 notificationQueue——operationQueue 是通知投递队列。
        query.operationQueue = .main
        guard query.start() else {
            Self.logger.error("NSMetadataQuery.start() 失败，监控未启动（under \(root.path, privacy: .public)）")
            return
        }
        metadataQuery = query

        // 只观察结果变化（didStart/didFinishGathering 通知不触发重索引）。
        // 本 SDK 的 NSMetadataQuery NSNotificationName C 常量对 Swift 不可见（swiftc typecheck 探针验证：
        // DidStartGathering 等同样缺失）；用运行时字符串名——ObjC 常量的值即符号名（Apple 文档同此）。
        queryObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("NSMetadataQueryDidUpdateNotification"),
            object: query,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleLibraryChanged()
            }
        }
    }

    /// 停止监控并复位重入标志（AppModel 退出路径 / 重复 start 前调用）。
    func stopMonitoring() {
        if let queryObserver {
            NotificationCenter.default.removeObserver(queryObserver)
        }
        queryObserver = nil
        metadataQuery?.stop()
        metadataQuery = nil
        reindexInFlight = false
        reindexPending = false
    }

    /// 触发 index() 的唯一入口（Fix I-1 单 chokepoint）：NSMetadataQuery 事件与启动时的静默
    /// 重索引都走这里，保证永不并发两个 index()（任一触发源）。
    /// 重入语义不变：索引进行中 → 记 pending 即返回；否则置 in-flight、await index()，
    /// 完成后清 in-flight；有 pending 则清 pending 并递归一次跟随重跑。
    func triggerIndex() async {
        guard let indexer else { return }
        if reindexInFlight {
            reindexPending = true
            return
        }
        reindexInFlight = true
        _ = await indexer.index()
        reindexInFlight = false
        if reindexPending {
            reindexPending = false
            await triggerIndex()
        }
    }

    private func handleLibraryChanged() {
        Task { @MainActor [weak self] in
            await self?.triggerIndex()
        }
    }
}
