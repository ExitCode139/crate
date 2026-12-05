import CoreData
import Foundation
import os

/// Prefetch 限制常量（T13/R1，plan L512 逐字）：车机连接 5；常规取 2–3 区间上限。
enum PrefetchLimits {
    static let carConnect = 5      // spec 7.5：车机连接预取数（T14 接线）
    static let normalAdvance = 3   // 常规 advance 预取数（plan L512）
}

/// PrefetchSelection 纯函数（T13/R2，plan L513–516 算法钉死）：按队列顺序取前 limit 个
/// state != .onDevice && != .missing 的 path（保持原序；.downloading 满足条件且 keepOnDevice 幂等）。
enum PrefetchSelection {
    static func selection(upcomingPaths: [String], localStates: [String: TrackLocalState], limit: Int) -> [String] {
        var result: [String] = []
        for path in upcomingPaths {
            guard let state = localStates[path], state != .onDevice, state != .missing else {
                continue  // unknown-state（字典缺 key）→ skip（R2）
            }
            result.append(path)
            if result.count >= limit { break }
        }
        return result
    }
}

/// PrefetchService（T13/R1，@MainActor）：预取队列前 N 首 + 播放前确保可用。
///
/// - `prefetch(trackIDs:limit:)` = best-effort **零 surface**（R3）：fetch miss / 部分失败仅 Logger；
///   用户请求路径 ensureAvailable 才必须 surface。
/// - `ensureAvailable(_:progress:) async` 分支表（R3）：.onDevice → 立即返回；.downloading → 等待循环；
///   .onDemand → keepOnDevice 后等待循环；**.missing → 自行 surface 一次**（不调 keepOnDevice，防双重）。
/// - 完成检测机制 = **有界 resourceValues 重探循环**（R3）：`Task.sleep` 1s 周期，无 NSMetadataQuery、无 Timer；
///   等待循环无超时（大文件合法慢），状态落回 .onDemand/.missing = 下载中断 → surface 一次返回；每轮检查 `Task.isCancelled`。
@MainActor
final class PrefetchService {

    private nonisolated static let logger = Logger(subsystem: "com.example.crate", category: "PrefetchService")

    private let context: NSManagedObjectContext
    private let tracker: LocalStateTracker

    /// 错误回调（R1 justified addition，默认 nil；R4：错误绝不静默）。
    var onError: ((String) -> Void)?

    init(mainContext: NSManagedObjectContext, tracker: LocalStateTracker) {
        self.context = mainContext
        self.tracker = tracker
    }

    /// 同步透传探测（R1 justified addition）：coordinator 快路径分支判定用，纯 FS 探测零 Core Data fetch。
    func localState(for relativePath: String) -> TrackLocalState {
        return tracker.state(for: relativePath).state
    }

    // MARK: - prefetch（best-effort，R3）

    /// 预取队列前 limit 首：fetch track → PrefetchSelection.selection → keepOnDevice。
    /// best-effort **零 surface**（R3）：fetch miss / 部分失败仅 Logger；用户请求路径 ensureAvailable 才必须 surface。
    func prefetch(trackIDs: [String], limit: Int) {
        // fetch tracks by IDs
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id IN %@", trackIDs)
        guard let fetched = try? context.fetch(request), !fetched.isEmpty else {
            Self.logger.debug("prefetch：fetch miss（trackIDs 为空或 fetch 失败）")
            return
        }
        // T13 fix round 1（I1）：按 trackIDs 传入序重排——Core Data fetch 顺序不定，
        // 调用方 trackIDs（= state.upNext，有序）才是 selection"前 limit 个"的权威序。
        let tracks = Self.reorderTracks(fetched, byIDs: trackIDs)

        // build localStates map (relativePath → state)
        var localStates: [String: TrackLocalState] = [:]
        for track in tracks {
            localStates[track.relativePath] = tracker.state(for: track.relativePath).state
        }

        // select paths to prefetch
        let upcomingPaths = tracks.map(\.relativePath)
        let selectedPaths = PrefetchSelection.selection(
            upcomingPaths: upcomingPaths,
            localStates: localStates,
            limit: limit
        )

        guard !selectedPaths.isEmpty else {
            Self.logger.debug("prefetch：无需预取（全部 onDevice/missing 或已达 limit）")
            return
        }

        // keepOnDevice (best-effort；内部错误经 tracker.onStorageError surface，此处不重复)
        tracker.keepOnDevice(relativePaths: selectedPaths)
    }

    /// T13 fix round 1（I1）：按 trackIDs 传入序重排 fetch 结果（fetch 顺序不定；
    /// upNext 序 = 调用方权威序）。不在 trackIDs 的 id → 排尾（稳定排序保持其相对序）。
    static func reorderTracks(_ fetched: [Track], byIDs trackIDs: [String]) -> [Track] {
        var indexByID: [String: Int] = [:]
        for (i, id) in trackIDs.enumerated() where indexByID[id] == nil {
            indexByID[id] = i   // 重复 id → 首现优先
        }
        return fetched.sorted { lhs, rhs in
            (indexByID[lhs.id ?? ""] ?? Int.max) < (indexByID[rhs.id ?? ""] ?? Int.max)
        }
    }

    // MARK: - ensureAvailable（用户请求路径，R3/R4）

    /// 确保曲目可用：分支表（R3）+ 有界重探循环（R3）。
    /// - .onDevice → 立即返回；
    /// - .downloading → 等待循环；
    /// - .onDemand → keepOnDevice 后等待循环；
    /// - **.missing → 自行 surface 一次**（不调 keepOnDevice，防其内部 missing 报错双重 surface）。
    func ensureAvailable(_ trackID: String, progress: ((Double) -> Void)? = nil) async {
        // fetch track
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "id == %@", trackID)
        guard let track = (try? context.fetch(request))?.first else {
            onError?("播放失败：曲库中不存在 ID 为 \(trackID) 的曲目")
            return
        }

        let relativePath = track.relativePath
        var currentState = tracker.state(for: relativePath).state

        // 分支表（R3）
        switch currentState {
        case .onDevice:
            return  // 立即返回

        case .missing:
            // R3：自行 surface 一次（不调 keepOnDevice，防其内部 missing 报错双重 surface）
            onError?("播放失败：\(track.fileName) 的本地文件已缺失，无法重新下载")
            return

        case .downloading, .onDemand:
            break  // 进入等待循环

        @unknown default:
            break
        }

        // .onDemand → keepOnDevice（.downloading 幂等 no-op）
        if currentState == .onDemand {
            tracker.keepOnDevice(relativePaths: [relativePath])
            currentState = tracker.state(for: relativePath).state
            // keepOnDevice 后可能变 .missing（文件已整体消失）→ surface
            if currentState == .missing {
                onError?("播放失败：\(track.fileName) 的本地文件已缺失，无法重新下载")
                return
            }
        }

        // 等待循环（R3：有界 resourceValues 重探；Task.sleep 1s 周期；无超时；每轮检查 isCancelled）
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)  // 1s

            currentState = tracker.state(for: relativePath).state

            switch currentState {
            case .onDevice:
                return  // 下载完成

            case .downloading:
                continue  // 继续等待（progress v1 恒不供值，R1）

            case .onDemand, .missing:
                // R3：状态落回 .onDemand/.missing = 下载中断 → surface 一次返回
                onError?("播放失败：\(track.fileName) 下载中断（本地文件缺失或按需状态）")
                return

            @unknown default:
                continue
            }
        }
    }
}
