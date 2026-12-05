import CoreData
import Intents
import OSLog

/// T15（R1/R3）：SiriMediaContext — INMediaUserContext。
///
/// SDK 查证（INMediaUserContext.h / INUserContext.h 实证）：本 SDK 仅
/// subscriptionStatus + numberOfLibraryItems 两个属性（becomeCurrent 在基类 INUserContext，
/// NS_EXTENSION_UNAVAILABLE——仅 app 调用，本类即 app 侧）；plan 提及的 playbackRate/mediaKind
/// 不存在于本 SDK → 未实现（report 披露）。
/// R3 单收口 refresh(on:)：app 启动（CrateApp.swift）/ 导入成功（AppModel.runImport）/
/// 首索引完成（AppModel.start）三调用点。
final class SiriMediaContext: INMediaUserContext {

    private static let logger = Logger(subsystem: "com.example.crate", category: "SiriIntents")

    /// 曲库计数刷新 + becomeCurrent。fetch 失败兜底 0；becomeCurrent 为 void API（无失败面），
    /// 全程绝不 trap（R3：失败只 log 不 crash——本实现无抛出路径，日志留痕）。
    static func refresh(on context: NSManagedObjectContext) {
        let ctx = SiriMediaContext()
        ctx.subscriptionStatus = .notSubscribed
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Track")
        let count = (try? context.count(for: request)) ?? 0
        ctx.numberOfLibraryItems = count
        ctx.becomeCurrent()
        Self.logger.debug("SiriMediaContext becomeCurrent：numberOfLibraryItems=\(count)")
    }

    /// R4：Track → INMediaItem。
    /// SDK 查证缺口：本 SDK INMediaItem 指定初始化器仅 identifier/title/type/artwork/artist
    /// （INMediaItem.h L22–26，无 duration 参数）→ duration 不映射（report 披露）。
    /// identifier = trackID（id 缺失兜底 relativePath——库内稳定唯一）。
    static func mediaItem(from track: Track) -> INMediaItem {
        // SDK 查证：INImage.h 无 UIImage 初始化器（仅 imageNamed/imageWithImageData/imageWithURL）
        // → coverArtData（Data）直接走 INImage(imageData:)，无需 UIImage 中转。
        let artwork = track.coverArtData.map { INImage(imageData: $0) }
        return INMediaItem(
            identifier: track.id ?? track.relativePath,
            title: track.title ?? track.fileName,
            type: .music,
            artwork: artwork,
            artist: track.artist
        )
    }

    /// R4：曲目本地搜索（**新建**于本文件——T7 视图 view-local 搜索不抽取，零 drift）。
    /// artist/title CONTAINS[c] OR predicate；两者均 nil/空 → []（不发搜索，诚实返回）。
    static func searchTracks(artist: String?, title: String?, in context: NSManagedObjectContext) -> [Track] {
        var clauses: [NSPredicate] = []
        if let artist, !artist.isEmpty {
            clauses.append(NSPredicate(format: "artist CONTAINS[c] %@", artist))
        }
        if let title, !title.isEmpty {
            clauses.append(NSPredicate(format: "title CONTAINS[c] %@", title))
        }
        guard !clauses.isEmpty else { return [] }
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = clauses.count == 1 ? clauses[0] : NSCompoundPredicate(orPredicateWithSubpredicates: clauses)
        request.fetchLimit = 50
        return (try? context.fetch(request)) ?? []
    }
}

/// T15（R1/R4）：INPlayMediaIntent handler——resolve（本地搜索）+ handle（playNow）。
///
/// SDK 查证（R2）：本 SDK INPlayMediaIntentHandling.h 仅 completion-based
/// handle/resolve（无 async overload）→ completion-based；mainContext / PlayerCoordinator
/// 均 @MainActor → resolve/handle 皆经 Task { @MainActor } 跳转后调 completion。
final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {

    /// resolve：mediaSearch（SDK 查证：INMediaSearch 无 query/artistNames 复数字段 →
    /// artistName/mediaName 为最近诚实映射）→ 本地搜索 → INMediaItem 数组；
    /// 无匹配 → unsupported()（SDK 查证：noMatches 不存在于本 SDK → 诚实无匹配面，report 披露）。
    func resolveMediaItems(for intent: INPlayMediaIntent,
                           with completion: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void) {
        Task { @MainActor in
            let tracks = Self.localTracks(for: intent)
            guard !tracks.isEmpty else {
                completion([INPlayMediaMediaItemResolutionResult.unsupported()])
                return
            }
            completion(INPlayMediaMediaItemResolutionResult.successes(with: tracks.map { SiriMediaContext.mediaItem(from: $0) }))
        }
    }

    /// handle：resolved item identifier（resolve 的 trackID）优先，否则本地搜索首命中 →
    /// player.playNow → .success。playNow 前置条件（曲库 root nil 等）走既有 coordinator
    /// 错误面（onError → playerError 中文 alert），不重复 surface（R4）。
    func handle(intent: INPlayMediaIntent, completion: @escaping (INPlayMediaIntentResponse) -> Void) {
        Task { @MainActor in
            guard let appModel = AppModel.shared else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            let trackID: String?
            if let resolvedID = intent.mediaItems?.first?.identifier {
                trackID = resolvedID
            } else {
                trackID = Self.localTracks(for: intent).first.map { $0.id ?? $0.relativePath }
            }
            guard let trackID else {
                completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                return
            }
            appModel.player.playNow(trackID: trackID)
            let response = INPlayMediaIntentResponse(code: .success, userActivity: nil)
            completion(response)
            // R8：donate（许可——个性化 Siri 建议；无授权时系统静默丢弃，report 披露）。
            INInteraction(intent: intent, response: response).donate(completion: nil)
        }
    }

    /// 本地搜索（resolve/handle 共用）：AppModel 未就绪 → []（诚实无匹配，不 crash）。
    /// @MainActor：AppModel.shared / mainContext 均主 actor 隔离（调用方皆在 Task { @MainActor } 内）。
    @MainActor
    private static func localTracks(for intent: INPlayMediaIntent) -> [Track] {
        guard let context = AppModel.shared?.mainContext else { return [] }
        let search = intent.mediaSearch
        return SiriMediaContext.searchTracks(artist: search?.artistName, title: search?.mediaName, in: context)
    }
}