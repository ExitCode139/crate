import Foundation

/// 导入执行器：把源文件/文件夹复制进 libraryRoot（iCloud Drive/Crate/），保留相对结构。
///
/// 钉死行为（rulings）：
/// - 幂等 = 覆盖：目标同相对路径已存在 → 覆盖（ruling 1）。
/// - 仅音频：扩展名（小写）在 `LibraryStore.audioExtensions` 的文件才导入；
///   选中文件夹里的其他文件跳过（ruling 2）。
/// - 结构（ruling 3）：文件夹 → `libraryRoot/<文件夹名>/...`（以自身名字为子目录，递归）；
///   散文件 → `libraryRoot/<文件名>`。
/// - 进度：每完成一个文件回调一次 `(已完成, 总数)`；总数 = 预先枚举出的白名单音频文件数。
///
/// 导入完成后，这些文件由已在运行的 NSMetadataQuery 监控重新索引进曲库——
/// 本类不碰索引管线（ruling 10）。
@MainActor
final class ImportService {

    private let libraryRoot: URL
    private let fileManager = FileManager.default

    /// (已完成文件数, 总数)。importFiles 结束（成功或抛错）后由调用方复位 UI 状态。
    var onImportProgress: ((Int, Int) -> Void)?

    init(libraryRoot: URL) {
        self.libraryRoot = libraryRoot
    }

    /// 把 `sourceURLs`（文件与文件夹混合）复制进 libraryRoot。
    /// NSFileCoordinator 协调 iCloud Drive 读写（源若是 evicted 占位文件会触发下载）。
    func importFiles(at sourceURLs: [URL]) async throws {
        let root = libraryRoot
        let fm = fileManager
        // 预枚举白名单音频文件 → total；重 I/O 放到主 actor 之外，保持 UI 响应。
        let plan = await Task.detached(priority: .userInitiated) {
            Self.plan(sourceURLs: sourceURLs, libraryRoot: root, fileManager: fm)
        }.value
        guard !plan.isEmpty else { return }

        var completed = 0
        for item in plan {
            try await Task.detached(priority: .userInitiated) {
                try Self.copyFile(item.source, to: item.destination, fileManager: fm)
            }.value
            completed += 1
            onImportProgress?(completed, plan.count)
        }
    }

    // MARK: - 计划（主 actor 外）

    private struct ImportItem {
        let source: URL
        let destination: URL
    }

    nonisolated private static func plan(sourceURLs: [URL], libraryRoot: URL, fileManager: FileManager) -> [ImportItem] {
        var items: [ImportItem] = []
        for source in sourceURLs {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                // 文件夹 → 以自身名字作为库内子目录（递归）
                let destinationRoot = libraryRoot.appendingPathComponent(source.lastPathComponent, isDirectory: true)
                appendAudioFiles(under: source, into: destinationRoot, fileManager: fileManager, items: &items)
            } else if LibraryStore.audioExtensions.contains(source.pathExtension.lowercased()) {
                // 散文件 → 库根（仅收普通文件，Fix round B/S1：符号链接跳过——copyFile 会复制
                // 目标内容，无此 guard 时符号链接种子可把库外内容复制入库；对齐 whitelistedAudioFiles）
                guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey]),
                      values.isRegularFile == true else { continue }
                items.append(ImportItem(
                    source: source,
                    destination: libraryRoot.appendingPathComponent(source.lastPathComponent)
                ))
            }
            // 非音频散文件 → 跳过（ruling 2）
        }
        return items
    }

    /// 递归枚举目录内所有白名单音频（普通文件，扩展名不区分大小写）。
    /// plan（构建导入项）与 countAudioFiles（全非音频预检）共用同一遍历，不重复实现。
    nonisolated private static func whitelistedAudioFiles(under directory: URL, fileManager: FileManager) -> [URL] {
        let rootPath = directory.standardizedFileURL.path
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else { return [] }
        var audio: [URL] = []
        for case let url as URL in enumerator {
            guard LibraryStore.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            audio.append(url)
        }
        return audio
    }

    nonisolated private static func appendAudioFiles(
        under directory: URL,
        into destinationRoot: URL,
        fileManager: FileManager,
        items: inout [ImportItem]
    ) {
        let rootPath = directory.standardizedFileURL.path
        for url in whitelistedAudioFiles(under: directory, fileManager: fileManager) {
            let relativePath = String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1))
            items.append(ImportItem(source: url, destination: destinationRoot.appendingPathComponent(relativePath)))
        }
    }

    /// 批内白名单音频文件数（目录递归；散文件看扩展名）——"全非音频"预检用（Fix round 1）。
    /// nonisolated：纯文件系统只读（仅元数据枚举，不读文件内容），不碰 actor 状态。
    /// 当前唯一调用点（AppModel.runImport）在主 actor 上同步执行——元数据枚举开销可接受；
    /// 保留 nonisolated 以便曲库变大时移到主 actor 外，不改行为。
    nonisolated func countAudioFiles(in urls: [URL]) -> Int {
        let fileManager = FileManager.default
        var count = 0
        for source in urls {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                count += Self.whitelistedAudioFiles(under: source, fileManager: fileManager).count
            } else if LibraryStore.audioExtensions.contains(source.pathExtension.lowercased()) {
                count += 1
            }
        }
        return count
    }

    // MARK: - 复制（主 actor 外）

    nonisolated private static func copyFile(_ source: URL, to destination: URL, fileManager: FileManager) throws {
        let destDir = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

        // 覆盖走 **atomic overwrite**（Fix round 1）：目标已存在 → 先复制到同目录 UUID 命名的
        // 临时兄弟文件，再 `replaceItem` 原子替换目标；任一步失败 → 删临时兄弟 + 抛错，**原目标文件
        // 保持完好**（旧实现"先删后写"会在写失败中途永久丢失已导入文件，留下残缺目标）。
        // 注：不用 moveItem——它不覆盖已存在目标（直接抛 FileExists）；replaceItem 是系统
        // crash-safe 原子替换原语（目标不存在时退化为 move）。
        // 目标不存在 → 直接写目标。
        //
        // NSFileCoordinator：与 iCloud Drive 上的其他进程协调读写
        // （源若是 evicted 占位文件会先下载）；写入用默认 options = "更新该 item"。
        // 注：batch 版 NSFileCoordinator.prepare(forReadingItemsAt:options:writingItemsAt:options:error:byAccessor:)
        // 是存在的；这里刻意选单文件 overload 是为了逐文件错误粒度（单个文件失败只影响该文件，
        // 不牵连整批）。accessor block 内的错误在调用返回后统一抛出。
        let writeTarget = fileManager.fileExists(atPath: destination.path)
            ? destDir.appendingPathComponent("crate-import-\(UUID().uuidString)")
            : destination
        var coordinationError: NSError?
        var accessorError: (any Error)?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(
            readingItemAt: source,
            options: [],
            writingItemAt: writeTarget,
            options: [],
            error: &coordinationError,
            byAccessor: { readURL, writeURL in
                do {
                    // 协调器传入的是实际读/写目标 URL。
                    try fileManager.copyItem(at: readURL, to: writeURL)
                } catch {
                    accessorError = error
                }
            }
        )
        if let coordinationError {
            try? fileManager.removeItem(at: writeTarget)
            throw coordinationError
        }
        if let accessorError {
            try? fileManager.removeItem(at: writeTarget)
            throw accessorError
        }
        if writeTarget != destination {
            do {
                // 同卷原子替换；失败则清理临时兄弟，原目标不受影响。
                try fileManager.replaceItem(at: destination,
                                            withItemAt: writeTarget,
                                            backupItemName: nil,
                                            resultingItemURL: nil)
            } catch {
                try? fileManager.removeItem(at: writeTarget)
                throw error
            }
        }
    }
}
