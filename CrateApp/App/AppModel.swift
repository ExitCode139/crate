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

    /// 可测性钩子 B（自动化测试系统 Task 3）：播种模式标记——start() 的 -UITestSeed
    /// 分支置 true。`handleForeground()` 据此跳过 App Group 队列消费：
    /// `PendingImports.pendingDirectory()` 对 App Group 容器 force-unwrap（其注释的
    /// 前提「已登录 iCloud + 签名可用」在播种模式下不成立——未签名测试构建无该容器，
    /// 实测 crash）；播种测试不依赖 Share Extension 队列。
    private var isSeedMode = false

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

    // MARK: - T17 条目 1：AVAudioSession 路由/中断自愈状态

    /// 路由/中断观察者 token（configureAudioSession 注册；deinit 移除——仓库先例
    /// AVPlayerEngine.deinit / NowPlayingController.deinit）。
    private var audioSessionObservers: [NSObjectProtocol] = []
    /// 中断续播意图："被中断自动暂停、待自动续播"（brief 条目 1 钉死语义）。
    private var shouldResumeAfterInterruption = false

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

        // 可测性钩子 B（自动化测试系统 Task 3）：-UITestSeed 环境变量存在时绕过 iCloud 门禁——
        // 曲库根改用 app 容器内本地目录（不依赖 ubiquity 容器），并把种子目录内白名单音频
        // 复制进库触发 Indexer。仅带参生效；无参生产路径不变（release 构建无此环境变量）。
        let seedDir: String? = {
            guard let value = ProcessInfo.processInfo.environment["UITestSeed"], !value.isEmpty else {
                return nil
            }
            return value
        }()

        // 未登录 iCloud（无 ubiquityIdentityToken）→ 停留引导页。
        //（播种分支跳过此门禁——本地曲库根，无 iCloud 依赖。）
        if seedDir == nil {
            guard FileManager.default.ubiquityIdentityToken != nil else {
                phase = .onboarding
                return
            }
        }

        // 容器解析/创建失败（nil container）→ 同样停留引导页，永不 crash。
        do {
            // 可测性钩子 B：播种分支 → 本地曲库根（Documents/Crate-Test）；否则原 iCloud 容器路径。
            let root: URL
            if let seedDir {
                isSeedMode = true // 播种模式标记（handleForeground 消费，见属性注释）。
                // 种子校验（Fix round B，S1/C1——错误绝不静默）：绝对路径 + 无 `..` 成分 +
                // 存在且是目录；不合格 → Logger.error + throw → 停留 onboarding（与其它启动失败同路）。
                let seedURL = URL(fileURLWithPath: seedDir)
                guard seedDir.hasPrefix("/"), !seedURL.pathComponents.contains("..") else {
                    Self.logger.error("UITestSeed 不合格（须为绝对路径且不含 `..` 成分）：\(seedDir, privacy: .public)")
                    throw LibraryStore.LibraryError.seedLibraryInvalid(seedDir)
                }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: seedURL.path, isDirectory: &isDir), isDir.boolValue else {
                    Self.logger.error("UITestSeed 不存在或非目录：\(seedDir, privacy: .public)")
                    throw LibraryStore.LibraryError.seedLibraryInvalid(seedDir)
                }
                root = try libraryStore.ensureLocalLibraryFolder()
            } else {
                root = try libraryStore.ensureLibraryFolder()
            }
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
            // 可测性钩子 B：播种复制——复用 ImportService（plan 按白名单
            // LibraryStore.audioExtensions 递归过滤，rejection.ape 等白名单外文件自然跳过）；
            // 失败同样停留引导页（永不 crash）。
            if let seedDir {
                // 可测性钩子 B（Task 8 裁决 2）：播种前清库——Reconciler「两边都有 → 无 op」
                // 使重播种不幂等，上一 journey 的合法写入（改题/建歌单）会跨运行持续污染
                // （见 Indexer.resetLibrary 注释与 task-8-report）。仅 -UITestSeed 门控。
                let seedURL = URL(fileURLWithPath: seedDir)
                let importer = ImportService(libraryRoot: root)
                // 零音频预检（Fix round B，C1）：种子目录无白名单音频 → 响亮失败
                // （Logger.error → throw → onboarding），不再静默成功空库——防
                // 「播种 0 曲目」被误导归因为索引/显示问题（错误绝不静默红线）。
                guard importer.countAudioFiles(in: [seedURL]) > 0 else {
                    Self.logger.error("UITestSeed 无白名单音频（先跑 scripts/make-fixtures.sh？）：\(seedDir, privacy: .public)")
                    throw LibraryStore.LibraryError.seedLibraryInvalid(seedDir)
                }
                try Indexer.resetLibrary(context: persistence.mainContext)
                try await importer.importFiles(at: [seedURL])
            }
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
        // 可测性钩子 B：播种模式跳过 App Group 队列消费——PendingImports.pendingDirectory()
        // 对 App Group 容器 force-unwrap，未签名测试构建无该容器（实测 crash，见 isSeedMode 注释）。
        guard !isSeedMode else { return }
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
    /// T17 条目 1：配置后注册路由/中断自愈观察者（start() 幂等 → 不重复注册）。
    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            Self.logger.error("AVAudioSession 配置失败：\(error.localizedDescription)")
        }
        registerAudioSessionObservers()
    }

    /// T17 条目 1：注册 AVAudioSession 路由/中断观察者（block-based token 持有，deinit 移除）。
    /// queue: .main → 回调在主线程投递；闭包经 MainActor.assumeIsolated 跳入主 actor
    /// （仓库先例 CarPlayInterfaceController.trackRow handler；brief 条目 1 线程裁决）。
    private func registerAudioSessionObservers() {
        let center = NotificationCenter.default
        audioSessionObservers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleRouteChange(note)
            }
        })
        audioSessionObservers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            MainActor.assumeIsolated {
                self?.handleInterruption(note)
            }
        })
    }

    /// T17 条目 1：路由变化——耳机/蓝牙等"个人输出"拔出（变更后全失）且正在播放 → 暂停
    /// （不从外放轰出）。判定在纯函数 shouldPauseOnRouteChange（TDD）；
    /// AVAudioSessionRouteDescription 不可单测构造 → 纯函数取端口类型数组抽象输入。
    /// "插回 → 自动续播"默认不做（brief 裁决：可能令人意外；report 披露）。
    private func handleRouteChange(_ note: Notification) {
        let previous = note.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
            as? AVAudioSessionRouteDescription
        let previousPorts = previous?.outputs.map(\.portType) ?? []
        let currentPorts = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        guard Self.shouldPauseOnRouteChange(previousPorts: previousPorts, currentPorts: currentPorts),
              player.isPlaying else { return }
        // 暂停入口：togglePlayPause() 的 isPlaying 守卫路径（brief 条目 1 最小路径，
        // 不加 PlayerCoordinator pause()/resume()——范围锁 ≤1 justified addition 留给条目 2）。
        player.togglePlayPause()
    }

    /// T17 条目 1：中断——began：播放中 → 暂停 + 记续播意图；
    /// ended：有意图且未播放 → setActive 重新激活 + 续播（尊重 shouldResume：
    /// 用户自行暂停/无意图 → 不自动续播）。判定纯函数化（TDD）。
    private func handleInterruption(_ note: Notification) {
        guard let typeNumber = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber,
              let type = AVAudioSession.InterruptionType(rawValue: typeNumber.uintValue) else { return }
        switch type {
        case .began:
            if Self.interruptionBegan(isPlaying: player.isPlaying) {
                player.togglePlayPause()
                shouldResumeAfterInterruption = true
            }
        case .ended:
            if Self.interruptionEnded(shouldResume: shouldResumeAfterInterruption,
                                      isPlaying: player.isPlaying) {
                reactivateAudioSession()
                player.togglePlayPause()
            }
            shouldResumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    /// T17 条目 1：中断结束后重新激活 session（setActive(true)；失败只记日志——
    /// 与 configureAudioSession 同策略，永不 trap）。
    private func reactivateAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            Self.logger.error("AVAudioSession 重新激活失败：\(error.localizedDescription)")
        }
    }

    // MARK: - T17 条目 1 纯函数（TDD；@MainActor 类上的 static → 继承主 actor 隔离，测试类 @MainActor 直调）

    /// "个人输出"端口类型（耳戴/车载/USB 音频）：拔出后音频将改走扬声器 → 应暂停。
    /// 取 headphones/bluetoothA2DP/carAudio/usbAudio 四类（brief 钉死耳机/蓝牙；
    /// carAudio/usbAudio 同理——断开即回扬声器，report 披露扩展）。
    private static let personalOutputPorts: Set<AVAudioSession.Port> = [
        .headphones, .bluetoothA2DP, .carAudio, .usbAudio,
    ]

    /// 路由变化暂停判定（T17，纯函数）：变更前存在"个人输出"且变更后全部失去（拔出）→ true；
    /// 插回/全程扬声器/个人输出仍在/从无个人输出 → false。
    static func shouldPauseOnRouteChange(previousPorts: [AVAudioSession.Port],
                                         currentPorts: [AVAudioSession.Port]) -> Bool {
        let hadPersonalOutput = previousPorts.contains { personalOutputPorts.contains($0) }
        let hasPersonalOutput = currentPorts.contains { personalOutputPorts.contains($0) }
        return hadPersonalOutput && !hasPersonalOutput
    }

    /// 中断 began 判定（T17，纯函数）：返回新续播意图值——仅"播放中被中断自动暂停"
    /// 才记录意图（true）；用户已自行暂停 → 不记录（false）→ ended 尊重 shouldResume 不续播。
    static func interruptionBegan(isPlaying: Bool) -> Bool {
        isPlaying
    }

    /// 中断 ended 判定（T17，纯函数）：有意图且当前未播放 → 自动续播（true）。
    /// 无意图（用户自行暂停/手动暂停过）→ 不续播；已在播放（中断期间已恢复）→ 不双重续播。
    static func interruptionEnded(shouldResume: Bool, isPlaying: Bool) -> Bool {
        shouldResume && !isPlaying
    }

    deinit {
        // T17：移除 AVAudioSession 观察者（仓库先例：AVPlayerEngine.deinit / NowPlayingController.deinit）。
        for observer in audioSessionObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
