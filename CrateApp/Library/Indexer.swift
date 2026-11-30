import CoreData
import Foundation
import os

/// 一次索引运行的计数报告（接口钉死：upserted/missingMarked/unchanged）。
struct IndexReport: Equatable {
    var upserted: Int
    var missingMarked: Int
    var unchanged: Int
}

/// 索引管线：scan → Reconciler.reconcile → MetadataParser → 写 Core Data。
///
/// 并发：扫描与解析在 Task.detached（非主线程）执行，Core Data 写入在主线程（mainContext）。
/// `index()` 无进度回调（接口钉死）——UI 侧只显示 indeterminate 进度。
/// Review Focus #2：`.markMissing` 只改 localState，**永不删除记录**、不动播放。
/// 决策 D1：tombstone 行（localState == "missing"）不算"库中已有"——消失后重现的文件
/// 产生 `.upsert` 并就地更新恢复（见 IndexerTests.test_reappearedFileRestored）。
@MainActor
final class Indexer {

    private nonisolated static let logger = Logger(subsystem: "com.example.crate", category: "Indexer")

    private let store: LibraryStore
    private let context: NSManagedObjectContext

    init(store: LibraryStore, context: NSManagedObjectContext) {
        self.store = store
        self.context = context
    }

    func index() async -> IndexReport {
        // root 未设置 = 未初始化状态：直接 no-op（与 fetch 失败同防御模式）——
        // 否则空扫描结果会把全部 active 记录误标 .markMissing。
        guard let root = store.libraryRootURL else {
            Self.logger.warning("index() skipped: libraryRootURL 未设置（需先 ensureLibraryFolder）")
            return IndexReport(upserted: 0, missingMarked: 0, unchanged: 0)
        }

        let scanned = await store.scan()
        let scannedPaths = Set(scanned.map(\.relativePath))

        let existing: [Track]
        do {
            let request = NSFetchRequest<Track>(entityName: "Track")
            existing = try context.fetch(request)
        } catch {
            // 取不到现有记录则本轮放弃（不基于空集合误标 missing）。
            Self.logger.error("fetch existing tracks failed, skipping this index: \(error.localizedDescription)")
            return IndexReport(upserted: 0, missingMarked: 0, unchanged: 0)
        }

        let existingByPath = Dictionary(existing.map { ($0.relativePath, $0) }, uniquingKeysWith: { first, _ in first })
        // D1：missing 行是 tombstone，对 reconcile 不算"库中已有"（重现 → .upsert 恢复）。
        let libraryPaths = Set(existing.filter { $0.localState != "missing" }.map(\.relativePath))

        let ops = Reconciler.reconcile(existingPaths: libraryPaths, scanned: scanned)

        // 解析移出主线程：全部 .upsert 文件在一个 detached 任务里跑（MetadataParser.parse 是同步阻塞调用）。
        let upsertFiles = ops.compactMap { op -> ScannedFile? in
            if case let .upsert(file) = op { return file }
            return nil
        }
        let parsedByPath: [String: ParsedMetadata] = await Task.detached(priority: .userInitiated) {
            Self.parseFiles(upsertFiles, root: root)
        }.value

        var upserted = 0
        var missingMarked = 0
        for op in ops {
            switch op {
            case .upsert(let file):
                let isInsert = existingByPath[file.relativePath] == nil
                let track = existingByPath[file.relativePath] ?? Self.insertTrack(context: context)
                Self.apply(file: file, metadata: parsedByPath[file.relativePath], to: track, isInsert: isInsert)
                upserted += 1

            case .markMissing(let path):
                // 只对实际状态变化计数（已 missing 的重发是幂等 no-op）。
                if let track = existingByPath[path], track.localState != "missing" {
                    track.localState = "missing"
                    missingMarked += 1
                }
            }
        }

        if upserted > 0 || missingMarked > 0 {
            do {
                try context.save()
            } catch {
                Self.logger.error("Core Data save failed: \(error.localizedDescription)")
            }
        }

        let unchanged = libraryPaths.intersection(scannedPaths).count
        return IndexReport(upserted: upserted, missingMarked: missingMarked, unchanged: unchanged)
    }

    // MARK: - Private

    private static func insertTrack(context: NSManagedObjectContext) -> Track {
        guard let entity = NSEntityDescription.entity(forEntityName: "Track", in: context) else {
            fatalError("Core Data model missing Track entity")
        }
        return Track(entity: entity, insertInto: context)
    }

    /// 写文件信息 + 解析元数据到 Track。insert 时设 id/addedAt（R8a：文件 mtime，取不到则本次扫描时间）；
    /// 更新时保留 addedAt（入库时间不变）。
    private static func apply(file: ScannedFile, metadata: ParsedMetadata?, to track: Track, isInsert: Bool) {
        if isInsert {
            track.id = UUID().uuidString
            track.addedAt = file.lastModified > .distantPast ? file.lastModified : Date()
        }
        track.relativePath = file.relativePath
        track.fileName = file.fileName
        track.fileSize = NSNumber(value: file.fileSize)
        // String 没有 pathExtension（那是 URL/NSString 的 API）。
        track.format = (file.fileName as NSString).pathExtension.lowercased()
        track.localState = "onDevice"
        if let metadata {
            track.title = metadata.title
            track.artist = metadata.artist
            track.album = metadata.album
            track.genre = metadata.genre
            track.coverArtData = metadata.coverArtData
            track.duration = metadata.duration.map { NSNumber(value: $0) }
            track.year = metadata.year.flatMap { Int16(exactly: $0) }.map { NSNumber(value: $0) }
        }
    }

    /// 非主线程批量解析：MetadataParser.parse + 封面链回退（内嵌 > 同目录 cover.jpg > nil）。
    nonisolated private static func parseFiles(_ files: [ScannedFile], root: URL) -> [String: ParsedMetadata] {
        var result: [String: ParsedMetadata] = [:]
        for file in files {
            let url = root.appendingPathComponent(file.relativePath)
            var metadata = MetadataParser.parse(fileURL: url)
            if metadata.coverArtData == nil {
                let sidecarURL = url.deletingLastPathComponent().appendingPathComponent("cover.jpg")
                metadata.coverArtData = try? Data(contentsOf: sidecarURL)
            }
            result[file.relativePath] = metadata
        }
        return result
    }
}
