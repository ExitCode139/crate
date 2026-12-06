import CarPlay
import CoreData
import Foundation
import os
import UIKit

/// T14（R2/R3 钉死）：CarPlay 模板构建。CPTabBarTemplate 两 tab：
/// - **歌单**：用户歌单（isSmart == false，name 升序）+ 智能歌单（SmartRule 四规则实时计算，
///   T7；裁决 5：绝不落库）→ 歌曲列表；
/// - **浏览**：专辑（封面缩略图 Track.coverArtData；AlbumsView 分组口径）+
///   文件夹（relativePath 顶层分组，T3 原语 FoldersView.topFolder）→ 歌曲列表。
///
/// 点歌曲 = `coordinator.playNow`（R3 钉死，T10 API）。车内无搜索（Siri 归 T15）。
///
/// R4（Now Playing）：只实现现代路径——.playback 会话播放时系统 mini player 自动出现
/// （AppModel.configureAudioSession，T10）；旧车机 CPNowPlayingTemplate 回退是 head-unit
/// 自动行为，不可编程分支，绝不发明 capability 检查。
///
/// R6：mainContext v1——handler 内直接 fetch（库规模小，无 faulting 风险）；性能优化后续 note。
///
/// R9：零预探接线（归 T16 承接；本文件零相关引用）。
enum CarPlayTemplates {

    private static let logger = Logger(subsystem: "com.example.crate", category: "CarPlay")

    /// R2 钉死入口（前两参逐字）。第三参自决披露：场景 interfaceController 由
    /// CarPlaySceneDelegate 注入，子列表 push 消费；nil → 顶层行仅可播不可 push（降级，不 crash）。
    static func root(coordinator: PlayerCoordinator,
                     context: NSManagedObjectContext,
                     interfaceController: CPInterfaceController? = nil) -> CPTabBarTemplate {
        let playlists = CPListTemplate(
            title: "歌单",
            sections: playlistSections(coordinator: coordinator, context: context, interfaceController: interfaceController)
        )
        playlists.emptyViewTitleVariants = ["暂无歌单"]
        let browse = CPListTemplate(
            title: "浏览",
            sections: browseSections(coordinator: coordinator, context: context, interfaceController: interfaceController)
        )
        browse.emptyViewTitleVariants = ["曲库为空"]
        // T17 条目 3："嘿 Siri"入口——两 tab 各加 assistantCellConfiguration
        // （iOS 15+，CPListTemplate.h L221；position .top + visibility .always +
        // action .playMedia，CPListTemplate.h L59 init 签名实证）。每模板独立实例
        // （不共享配置对象）。
        playlists.assistantCellConfiguration = CPAssistantCellConfiguration(
            position: .top, visibility: .always, assistantAction: .playMedia
        )
        browse.assistantCellConfiguration = CPAssistantCellConfiguration(
            position: .top, visibility: .always, assistantAction: .playMedia
        )
        return CPTabBarTemplate(templates: [playlists, browse])
    }

    // MARK: - 歌单 tab

    private static func playlistSections(coordinator: PlayerCoordinator,
                                         context: NSManagedObjectContext,
                                         interfaceController: CPInterfaceController?) -> [CPListSection] {
        var sections: [CPListSection] = []

        // 用户歌单：isSmart == false、name 升序——LibraryBrowser.refresh 同口径。
        let playlistRequest = NSFetchRequest<Playlist>(entityName: "Playlist")
        playlistRequest.predicate = NSPredicate(format: "isSmart == %@", NSNumber(value: false))
        playlistRequest.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        let userPlaylists = (try? context.fetch(playlistRequest)) ?? []
        if !userPlaylists.isEmpty {
            sections.append(CPListSection(
                items: userPlaylists.map { playlist in
                    navigationRow(title: playlist.name, interfaceController: interfaceController) {
                        // push 时实时取序（Playlist.sortedTracks，orderIndex 口径）。
                        trackListTemplate(title: playlist.name,
                                          tracks: playlist.sortedTracks(in: context),
                                          coordinator: coordinator)
                    }
                },
                header: "用户歌单",
                sectionIndexTitle: nil
            ))
        }

        // 智能歌单：四规则与手机侧歌单 tab 一致；push 时实时计算（绝不落库）。
        sections.append(CPListSection(
            items: SmartRule.allCases.map { rule in
                navigationRow(title: rule.title, interfaceController: interfaceController) {
                    let tracks = SmartPlaylistQueries.tracks(for: rule, in: fetchAllTracks(context), now: Date())
                    return trackListTemplate(title: rule.title, tracks: tracks, coordinator: coordinator)
                }
            },
            header: "智能歌单",
            sectionIndexTitle: nil
        ))
        return sections
    }

    // MARK: - 浏览 tab

    private static func browseSections(coordinator: PlayerCoordinator,
                                       context: NSManagedObjectContext,
                                       interfaceController: CPInterfaceController?) -> [CPListSection] {
        var sections: [CPListSection] = []
        let allTracks = fetchAllTracks(context)

        // 专辑：AlbumsView 同口径（nil → "未知专辑"，localizedStandardCompare 升序）。
        let albumGroups = Dictionary(grouping: allTracks) { $0.album ?? "未知专辑" }
            .map { (album: $0.key, tracks: $0.value) }
            .sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
        if !albumGroups.isEmpty {
            sections.append(CPListSection(
                items: albumGroups.map { group in
                    navigationRow(
                        title: group.album,
                        detailText: "\(group.tracks.count) 首",
                        image: group.tracks.first?.coverArtData.flatMap { UIImage(data: $0) },
                        interfaceController: interfaceController
                    ) {
                        // push 时实时过滤（会话内导入不陈旧）。
                        let tracks = fetchAllTracks(context).filter { ($0.album ?? "未知专辑") == group.album }
                        return trackListTemplate(title: group.album, tracks: tracks, coordinator: coordinator)
                    }
                },
                header: "专辑",
                sectionIndexTitle: nil
            ))
        }

        // 文件夹：T3 原语 FoldersView.topFolder 分组（根散文件 → "根目录"）。
        let folderNames = Dictionary(grouping: allTracks) { FoldersView.topFolder(of: $0) }.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        if !folderNames.isEmpty {
            sections.append(CPListSection(
                items: folderNames.map { folder in
                    navigationRow(title: folder, interfaceController: interfaceController) {
                        trackListTemplate(title: folder,
                                          tracks: tracksInFolder(named: folder, context: context),
                                          coordinator: coordinator)
                    }
                },
                header: "文件夹",
                sectionIndexTitle: nil
            ))
        }
        return sections
    }

    // MARK: - 行构建

    /// 导航行（歌单/专辑/文件夹）：点按 → push build() 产出的子列表。
    private static func navigationRow(title: String,
                                      detailText: String? = nil,
                                      image: UIImage? = nil,
                                      interfaceController: CPInterfaceController?,
                                      build: @escaping () -> CPTemplate) -> CPListItem {
        let item = CPListItem(text: title, detailText: detailText, image: image)
        item.handler = { [weak interfaceController] _, completion in
            if let interfaceController {
                interfaceController.pushTemplate(build(), animated: true)
            }
            completion()
        }
        return item
    }

    /// 歌曲行：点按 = playNow（R3 钉死）。显示口径与 TrackRow 一致（title ?? fileName / artist ?? 未知艺术家）。
    private static func trackRow(_ track: Track, coordinator: PlayerCoordinator) -> CPListItem {
        let item = CPListItem(
            text: track.title ?? track.fileName,
            detailText: track.artist ?? "未知艺术家",
            image: track.coverArtData.flatMap { UIImage(data: $0) }
        )
        item.userInfo = track.id
        item.handler = { [weak coordinator] selected, completion in
            if let trackID = (selected as? CPListItem)?.userInfo as? String, let coordinator {
                // CarPlay 主线程投递 item handler（UIKit 保证）；PlayerCoordinator 为 @MainActor。
                MainActor.assumeIsolated {
                    coordinator.playNow(trackID: trackID)
                }
            }
            completion()
        }
        return item
    }

    private static func trackListTemplate(title: String, tracks: [Track], coordinator: PlayerCoordinator) -> CPListTemplate {
        let template = CPListTemplate(
            title: title,
            sections: [CPListSection(items: tracks.map { trackRow($0, coordinator: coordinator) })]
        )
        template.emptyViewTitleVariants = ["暂无歌曲"]
        return template
    }

    // MARK: - 数据（R6：mainContext v1，直接 fetch）

    /// 全量 Track（addedAt 倒序，LibraryBrowser.refresh 同口径）。
    private static func fetchAllTracks(_ context: NSManagedObjectContext) -> [Track] {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.sortDescriptors = [NSSortDescriptor(key: "addedAt", ascending: false)]
        return (try? context.fetch(request)) ?? []
    }

    /// 文件夹内歌曲（FolderDetailView 同口径：根目录 = 无 "/"；子树 = 前缀匹配）。
    private static func tracksInFolder(named folder: String, context: NSManagedObjectContext) -> [Track] {
        fetchAllTracks(context).filter { track in
            if folder == FoldersView.rootFolderName {
                return !track.relativePath.contains("/")
            }
            return track.relativePath == folder || track.relativePath.hasPrefix(folder + "/")
        }
    }

    // MARK: - R3 钉死动作：加入队列 / 爱（触发点缺口披露）
    //
    // SDK 实证（R1 治理）：CarPlay **无行级长按/上下文菜单原语**——`CPActionItem` 在 SDK
    // 全 headers + tbd 零命中（不存在此类）；CPListItem 完整 API 面（iOS 26.2 SDK，
    // CPListItem.h 全 267 行核实）仅点按 handler，无 contextMenu/longPress/secondary action。
    // 生态佐证：Apple Music / Spotify / Podcasts 等 CarPlay 版均无行级菜单。
    // 两动作按钉死语义实现于此（T10 enqueue / T11 lovedAt toggle 先例），但**无行级触发点**
    // ——接线待控制器裁决（候选：T15 Siri 承接 / 改 tap 语义为动作 sheet）。不发明假 API（R4 治理）。

    /// 加入队列（R3 钉死；T10 API）：追加队列尾。
    static func enqueue(trackIDs: [String], coordinator: PlayerCoordinator) {
        MainActor.assumeIsolated {
            coordinator.enqueue(trackIDs: trackIDs)
        }
    }

    /// 爱 toggle（R3 钉死；T11 先例：Date()/nil + save）。
    static func toggleLove(of track: Track, context: NSManagedObjectContext) {
        track.lovedAt = track.lovedAt == nil ? Date() : nil
        do {
            try context.save()
        } catch {
            // 错误绝不静默：日志 surface（CarPlay 侧暂无 alert 面；随触发点裁决一并接线）。
            logger.error("CarPlay 爱 toggle 保存失败: \(error.localizedDescription)")
        }
    }
}