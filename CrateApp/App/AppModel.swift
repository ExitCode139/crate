import AVFoundation
import Combine
import CoreData
import Foundation
import os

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

    /// 导入进度 (已完成文件数, 总数)；nil = 空闲（由 ImportService.onImportProgress 驱动）。
    @Published private(set) var importProgress: (Int, Int)?
    /// 导入失败文案（不静默失败）；RootView 绑定中文 alert。nil = 无错误。
    @Published var importError: String?
    /// 存储操作失败文案（T8，错误绝不静默）；RootView 绑定中文 alert。nil = 无错误。
    @Published var storageError: String?
    /// 播放失败文案（T10，错误绝不静默）；RootView 绑定中文 alert。nil = 无错误。
    @Published var playerError: String?

    private nonisolated static let logger = Logger(subsystem: "com.example.crate", category: "AppModel")

    /// T14（R5）：app 级 shared accessor——CarPlay 场景 delegate 经此取 app 所有的
    /// PlayerCoordinator / mainContext。weak：AppModel 生命周期由 @StateObject 拥有，
    /// CarPlay 侧绝不延长它；释放后 shared 自动 nil（场景构建空态兜底，不 crash）。
    private static weak var sharedRef: AppModel?

    /// 共享入口（@MainActor 隔离；CarPlay delegate 在 MainActor.assumeIsolated 内读取——
    /// UIKit 场景回调主线程投递）。
    static var shared: AppModel? { sharedRef }

    init() {
        AppModel.sharedRef = self
    }

    /// 必须强持有 indexer（LibraryStore.startMonitoring 是弱引用）。
    private var indexer: Indexer?
    private var started = false

    private let libraryStore = LibraryStore()
    private let persistence = PersistenceController.shared

    /// Core Data 主上下文（T7 浏览层 LibraryBrowser 用）；只读透传，不暴露内部栈。
    var mainContext: NSManagedObjectContext { persistence.mainContext }

    /// 当前曲库根（T7 删除流程定位 track 本地文件用）；.ready 之前为 nil。
    var libraryRootURL: URL? { libraryStore.libraryRootURL }

    /// 本地状态跟踪器（T8，R11）：AppModel（@MainActor）持有；曲库根在 start() 成功
    /// 解析后同步给它，此前 tracker 内部 root 为 nil → 所有入口 no-op，绝不 trap。
    /// 最小 accessor 同 T7 先例（mainContext / libraryRootURL）。
    lazy var localStateTracker: LocalStateTracker = LocalStateTracker(
        mainContext: persistence.mainContext,
        onStorageError: { [weak self] message in
            self?.storageError = message
        }
    )

    /// PrefetchService（T13/R6）：lazy——首次使用前不创建；.ready do 块注入 player.prefetch。
    lazy var prefetchService = PrefetchService(
        mainContext: persistence.container.viewContext,
        tracker: localStateTracker
    )

    /// 播放协调器（T10）：持有 AVPlayer 引擎（lazy——首次使用前不创建播放器）；
    /// AppModel 是 @MainActor，init 与全部入口天然主线程。
    lazy var player: PlayerCoordinator = {
        let engine = AVPlayerEngine()
        // T13/R6：wire engine.onError → playerError（T10 M3 didFailToPlay 失败面接线）。
        engine.onError = { [weak self] message in
            self?.playerError = message
        }
        return PlayerCoordinator(
            engine: engine,
            store: libraryStore,
            context: persistence.mainContext
        )
    }()

    /// Now Playing 控制器（T11，R1）：player 就绪即创建并 start()（.ready 路径，
    /// 见 start()；T10 的 lazy player 意图自此被消费，report 披露）。start() 幂等。
    lazy var nowPlaying: NowPlayingController = NowPlayingController(coordinator: player)

    /// 幂等：.task 在 view 重新出现时可能再次调用。
    func start() async {
        guard !started else { return }
        started = true

        // T10（R6）：后台/锁屏播放能力（AVAudioSession .playback）——放在 iCloud 检查之前，
        // onboarding 阶段也配置好；失败只记日志（不 trap、不阻塞启动流程）。
        configureAudioSession()
        // T10（R7）：播放失败 surface（错误绝不静默）→ RootView 中文 alert。
        player.onError = { [weak self] message in
            self?.playerError = message
        }

        // 未登录 iCloud（无 ubiquityIdentityToken）→ 停留引导页。
        guard FileManager.default.ubiquityIdentityToken != nil else {
            phase = .onboarding
            return
        }

        // 容器解析/创建失败（nil container）→ 同样停留引导页，永不 crash。
        do {
            let root = try libraryStore.ensureLibraryFolder()
            // T8（R11）：曲库根解析成功后同步给 tracker（onboarding 分支已 return，
            // 走到这里 root 必非 nil）；此前 tracker 的入口全部 no-op。
            localStateTracker.setLibraryRootURL(root)
            // T13/R6：注入 prefetchService 到 player（.ready do 块）。
            player.prefetch = prefetchService
            // T13/R4：prefetchService.onError → playerError（错误绝不静默，surface 到 UI）。
            prefetchService.onError = { [weak self] message in
                self?.playerError = message
            }
            // T11（R1）：player 就绪即创建 NowPlayingController 并 start()（与 tracker
            // 初始化同处）——锁屏/控制中心 + 进度推送自此生效；start() 幂等。
            nowPlaying.start()
        } catch {
            phase = .onboarding
            return
        }

        let indexer = Indexer(store: libraryStore, context: persistence.mainContext)
        self.indexer = indexer

        if isFirstIndex() {
            phase = .indexing
            _ = await indexer.index()
            // T12（R5①）：首索引完成 → 排队分析（新库 = 全部曲目待分析）。
            queueReplayGainAnalysis()
            // T15（R3）：首索引完成 → becomeCurrent 刷新（曲库计数变化）。
            SiriMediaContext.refresh(on: persistence.mainContext)
            phase = .ready
        } else {
            phase = .ready
            // 静默后台同步走与监控事件相同的重入 guard（Fix I-1：防止与 startMonitoring 后
            // 立即到达的 NSMetadataQuery 事件触发的 index() 并发）。
            Task {
                await self.libraryStore.triggerIndex()
                // T12（R5②）：后台重索引完成后排队分析（同一 Task，库状态落定再入队）。
                self.queueReplayGainAnalysis()
            }
        }

        libraryStore.startMonitoring(indexer: indexer)

        // T6：启动收尾消费 App Group 导入队列（Share Extension 在 App 未运行时放进来的文件）。
        // 未登录 iCloud 的分支在上方已 return（phase == .onboarding），不会走到这里。
        await handleForeground()
    }

    /// launch/foreground 统一入口：消费 App Group 导入队列并导入。
    /// 未登录 iCloud（.onboarding）→ 不消费，pending 文件原样保留（用户登录后下次自然 pickup）。
    /// 显式 @MainActor（Fix round 1）：其内（含 runImport）的 @Published 写入全部在主 actor 发生。
    @MainActor
    func handleForeground() async {
        guard phase != .onboarding else { return }
        // 重入防护（Fix round 1）：导入进行中（importProgress 非 nil）不启动第二趟——
        // 新落地的 pending 文件留在队列，下次 foreground 再取（避免进度/错误状态被第二趟冲掉）。
        guard importProgress == nil else { return }
        // T8（R6）：恢复路径 piggyback 既有前景触发点（不加第二个 NSMetadataQuery / 轮询 timer）——
        // 在途下载确认完成（写回 .onDevice）+ "保留在设备"歌单被逐出/缺失的曲目重新下载（幂等）。
        localStateTracker.reconcile()
        let urls = PendingImports.takeAll()
        guard !urls.isEmpty else { return }
        await runImport(sourceURLs: urls)
    }

    /// ImportButton 入口：picker 已在 didPick 同步上下文复制到 app-temp staging，这里执行导入。
    func importPickedFiles(stagingURLs: [URL]) async {
        guard !stagingURLs.isEmpty else { return }
        // 重入防护（T7 C1）：与 handleForeground 同 guard——导入进行中（importProgress 非 nil）
        // 不启动第二趟。两条导入入口（队列/picker）都必须挡重入。
        guard importProgress == nil else { return }
        await runImport(sourceURLs: stagingURLs)
    }

    // MARK: - 导入执行（队列 / picker 两路共用）

    /// 跑一次导入并管理进度/错误/staging 清理。
    /// staging 清理语义（ruling 4）：成功 → 删除 staging 文件；失败 → 保留 staging 文件并报错（不静默）。
    /// 显式 @MainActor（Fix round 1）：importProgress / importError 的写入全部在主 actor 发生。
    @MainActor
    private func runImport(sourceURLs: [URL]) async {
        importError = nil
        defer { importProgress = nil }

        guard let root = libraryStore.libraryRootURL else {
            // phase != .onboarding 时 root 必已解析；此分支是防御兜底，显式报错而非静默。
            importError = "导入失败：曲库尚未就绪"
            return
        }

        let service = ImportService(libraryRoot: root)
        // 全非音频预检（Fix round 1）：批内零白名单音频 → 明确报错 + 清 staging，不调 importFiles
        //（旧行为：空计划直接静默返回，UI 只闪一下"导入中…"）。
        guard service.countAudioFiles(in: sourceURLs) > 0 else {
            importError = "没有可导入的音频文件"
            cleanupStaging(sourceURLs)
            return
        }
        importProgress = (0, 0)
        service.onImportProgress = { [weak self] done, total in
            self?.importProgress = (done, total)
        }
        do {
            try await service.importFiles(at: sourceURLs)
            cleanupStaging(sourceURLs)
            // T12（R5③）：新文件落地（已复制进曲库）→ 排队分析。
            queueReplayGainAnalysis()
            // T15（R3）：导入成功 → becomeCurrent 刷新（曲库计数变化）。
            SiriMediaContext.refresh(on: persistence.mainContext)
        } catch {
            // 失败：staging 文件保留（上面不执行 cleanup），显式报错。
            importError = "导入失败：\(error.localizedDescription)"
        }
    }

    /// 删除 staging 文件；staging 目录清空后顺带删除（best-effort，不动目录内其他内容）。
    private func cleanupStaging(_ urls: [URL]) {
        let fileManager = FileManager.default
        for url in urls {
            try? fileManager.removeItem(at: url)
        }
        if let first = urls.first {
            let stagingDir = first.deletingLastPathComponent()
            if (try? fileManager.contentsOfDirectory(atPath: stagingDir.path))?.isEmpty == true {
                try? fileManager.removeItem(at: stagingDir)
            }
        }
    }

    /// T12（R5）：新文件落地后排队 ReplayGain 分析——首索引 / 后台重索引 / 导入成功
    /// 三个触发点共用此 helper。监控重索引有意不接线（v1 下次启动/导入 pickup）。
    /// onStorageError → storageError（中文 alert，错误绝不静默）。
    private func queueReplayGainAnalysis() {
        ReplayGainAnalyzer.queueMissing(
            context: persistence.mainContext,
            root: libraryStore.libraryRootURL,
            onStorageError: { [weak self] message in
                self?.storageError = message
            }
        )
    }

    /// 库中尚无任何 Track 记录 → 首次索引（走 .indexing 进度页）。
    private func isFirstIndex() -> Bool {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Track")
        let count = (try? persistence.mainContext.count(for: request)) ?? 0
        return count == 0
    }

    /// AVAudioSession 配置（T10，R6）：category .playback + mode .default——
    /// 解锁后台/锁屏播放（配套 project.yml 的 UIBackgroundModes: audio）。
    /// 失败只 Logger.error（永不 trap）：session 配置失败不阻塞应用启动。
    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            Self.logger.error("AVAudioSession 配置失败：\(error.localizedDescription)")
        }
    }
}
