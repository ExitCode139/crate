import Combine
import CoreData
import Foundation

/// 应用生命周期状态机：首次启动流程（未登录 iCloud → 引导页；已登录 → 建库 → 首索引 → 监控）。
///
/// 首次启动（库中 0 条 Track）：.indexing（indeterminate 进度）→ index() → .ready。
/// 后续启动：直接 .ready，静默后台 index()，随后 startMonitoring。
@MainActor
final class AppModel: ObservableObject {

    enum Phase: Equatable {
        case onboarding   // 未登录 iCloud（或容器不可用）——停留，永不 crash
        case indexing     // 首次索引进行中（indeterminate；Indexer 接口无进度回调）
        case ready
    }

    @Published private(set) var phase: Phase = .onboarding

    /// 必须强持有 indexer（LibraryStore.startMonitoring 是弱引用）。
    private var indexer: Indexer?
    private var started = false

    private let libraryStore = LibraryStore()
    private let persistence = PersistenceController.shared

    /// 幂等：.task 在 view 重新出现时可能再次调用。
    func start() async {
        guard !started else { return }
        started = true

        // 未登录 iCloud（无 ubiquityIdentityToken）→ 停留引导页。
        guard FileManager.default.ubiquityIdentityToken != nil else {
            phase = .onboarding
            return
        }

        // 容器解析/创建失败（nil container）→ 同样停留引导页，永不 crash。
        do {
            _ = try libraryStore.ensureLibraryFolder()
        } catch {
            phase = .onboarding
            return
        }

        let indexer = Indexer(store: libraryStore, context: persistence.mainContext)
        self.indexer = indexer

        if isFirstIndex() {
            phase = .indexing
            _ = await indexer.index()
            phase = .ready
        } else {
            phase = .ready
            // 静默后台同步走与监控事件相同的重入 guard（Fix I-1：防止与 startMonitoring 后
            // 立即到达的 NSMetadataQuery 事件触发的 index() 并发）。
            Task { await self.libraryStore.triggerIndex() }
        }

        libraryStore.startMonitoring(indexer: indexer)
    }

    /// 库中尚无任何 Track 记录 → 首次索引（走 .indexing 进度页）。
    private func isFirstIndex() -> Bool {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Track")
        let count = (try? persistence.mainContext.count(for: request)) ?? 0
        return count == 0
    }
}
