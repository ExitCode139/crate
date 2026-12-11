import CoreData
import SwiftUI

/// 浏览层数据源（T7）：全部 Track + 用户歌单（isSmart == false）。
///
/// refresh 时机：
/// - init（.ready 首屏）；
/// - mainContext 保存后（Indexer 索引/对账、TrackInfoSheet 编辑、TrackDeleter 删除、
///   加歌单——所有写路径都经同一个主上下文，一个观察点全覆盖）；
/// - 下拉刷新（各 tab 的 .refreshable）。
///
/// 智能歌单不落库（裁决 5）——这里不存任何 smart Playlist 记录，
/// 由 PlaylistsView 每次显示时调 SmartPlaylistQueries 实时计算。
@MainActor
final class LibraryBrowser: ObservableObject {

    @Published private(set) var tracks: [Track] = []
    /// 用户歌单（isSmart == false）；按 name 升序。
    @Published private(set) var userPlaylists: [Playlist] = []
    /// 保存失败文案（错误绝不静默）：RootView 的 alert 消费；nil = 无错误。
    /// 沿用 T6 importError 模式；失败后用户可重试（重新触发同一动作）。
    @Published var saveError: String?

    /// 统一的保存失败文案（中文，说明可重试）。
    static let saveFailedMessage = "保存失败，请稍后重试"

    let context: NSManagedObjectContext
    private let libraryRootURL: URL?
    private var observer: NSObjectProtocol?

    convenience init(appModel: AppModel) {
        self.init(context: appModel.mainContext, libraryRootURL: appModel.libraryRootURL)
    }

    /// 轻量构造：直接给上下文（单测用 makeTestingStack()；生产走 init(appModel:)）。
    init(context: NSManagedObjectContext, libraryRootURL: URL? = nil) {
        self.context = context
        self.libraryRootURL = libraryRootURL
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: .NSManagedObjectContextDidSave,
            object: context,
            queue: .main
        ) { [weak self] _ in
            // 延到下一个主 actor tick，避免在 view 求值期间改 @Published。
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// track 本地文件 URL（删除流程用它定位文件）；曲库根未解析 → nil（TrackDeleter 按只删记录处理）。
    func fileURL(for track: Track) -> URL? {
        libraryRootURL.map { $0.appendingPathComponent(track.relativePath) }
    }

    func refresh() {
        let trackRequest = NSFetchRequest<Track>(entityName: "Track")
        trackRequest.sortDescriptors = [NSSortDescriptor(key: "addedAt", ascending: false)]
        tracks = (try? context.fetch(trackRequest)) ?? []

        let playlistRequest = NSFetchRequest<Playlist>(entityName: "Playlist")
        playlistRequest.predicate = NSPredicate(format: "isSmart == %@", NSNumber(value: false))
        playlistRequest.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        userPlaylists = (try? context.fetch(playlistRequest)) ?? []
    }

    // MARK: - 变更（加入歌单 / 新建歌单，裁决 4）

    /// track 加入歌单：orderIndex 追加到末尾。
    /// 幂等：(playlist, track) 已有 PlaylistItem 则跳过——重复点选 / 跨 session 再加
    /// 不产生重复行（F1；LibraryBrowserTests 单测钉死）。
    func add(track: Track, to playlist: Playlist) {
        let request = NSFetchRequest<PlaylistItem>(entityName: "PlaylistItem")
        request.predicate = NSPredicate(format: "playlist == %@ AND track == %@", playlist, track)
        let existing = (try? context.count(for: request)) ?? 0
        guard existing == 0 else { return }

        let item = PlaylistItem(context: context)
        item.id = UUID().uuidString
        item.playlist = playlist
        item.track = track
        item.orderIndex = NSNumber(value: nextOrderIndex(of: playlist))
        save()
    }

    /// 新建用户歌单（isSmart = false，smartRule = nil）；有 track 则同时加入。
    @discardableResult
    func createPlaylist(named name: String, with track: Track?) -> Playlist {
        let playlist = Playlist(context: context)
        playlist.id = UUID().uuidString
        playlist.name = name
        playlist.isSmart = NSNumber(value: false)
        playlist.createdAt = Date()
        if let track {
            add(track: track, to: playlist) // save 在 add 里
        } else {
            save()
        }
        return playlist
    }

    /// track 已在其中的用户歌单 rowID 集合——"加入歌单" sheet 打开时预载
    /// （F1：补 session 级 justAdded 的跨 session 盲区）。直接读各歌单 items 关系，无额外 fetch。
    func memberRows(of track: Track) -> Set<String> {
        Set(userPlaylists.filter { playlist in
            (playlist.items as? Set<PlaylistItem>)?.contains { $0.track == track } ?? false
        }.map(\.rowID))
    }

    /// 错误绝不静默：save 失败 → saveError（RootView 的 alert surface 给用户，可重试）。
    private func save() {
        do {
            try context.save()
        } catch {
            saveError = Self.saveFailedMessage
        }
    }

    private func nextOrderIndex(of playlist: Playlist) -> Int {
        let request = NSFetchRequest<PlaylistItem>(entityName: "PlaylistItem")
        request.predicate = NSPredicate(format: "playlist == %@", playlist)
        request.sortDescriptors = [NSSortDescriptor(key: "orderIndex", ascending: false)]
        request.fetchLimit = 1
        let items = (try? context.fetch(request)) ?? []
        if let maxItem = items.first {
            return maxItem.orderIndex.intValue + 1
        }
        return 1
    }
}

/// .ready 页：四 Tab 曲库浏览（歌曲 / 专辑 / 歌单 / 文件夹，裁决 4/5）。
///
/// T6 导入表面**逐字保留**（裁决 7）：toolbar ImportButton（挂在各 tab 的
/// NavigationStack 上——toolbar 需要导航上下文）、顶部进度胶囊（importProgress，
/// total == 0 显示"导入中…"）、"导入失败" alert（importError）。
struct RootView: View {
    @ObservedObject var appModel: AppModel
    @StateObject private var browser: LibraryBrowser

    /// Now Playing 全屏 sheet 开关（T11，R4：RootView @State 控制）。
    @State private var showNowPlaying = false

    init(appModel: AppModel) {
        self._appModel = ObservedObject(wrappedValue: appModel)
        self._browser = StateObject(wrappedValue: LibraryBrowser(appModel: appModel))
    }

    var body: some View {
        TabView {
            // tab 标识挂在 .tabItem 所在内容视图上（Task 2，UI 测试选择器）。
            TracksListView(appModel: appModel, browser: browser)
                .tabItem { Label("歌曲", systemImage: "music.note") }
                .a11y(A11yID.tabTracks)
            AlbumsView(appModel: appModel, browser: browser)
                .tabItem { Label("专辑", systemImage: "opticaldisc") }
                .a11y(A11yID.tabAlbums)
            PlaylistsView(appModel: appModel, browser: browser)
                .tabItem { Label("歌单", systemImage: "music.note.list") }
                .a11y(A11yID.tabPlaylists)
            FoldersView(appModel: appModel, browser: browser)
                .tabItem { Label("文件夹", systemImage: "folder") }
                .a11y(A11yID.tabFolders)
        }
        .overlay(alignment: .top) {
            if let (done, total) = appModel.importProgress {
                HStack(spacing: 8) {
                    ProgressView()
                    // total == 0 是预枚举完成前的过渡态（"导入中…"），之后为 (已完成, 总数)。
                    Text(total > 0 ? "导入中 \(done)/\(total)" : "导入中…")
                        .font(.footnote)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.top, 8)
            }
        }
        // Mini now-playing bar（T11，R4）：底部 overlay，currentTrackID != nil 时显示；
        // tap → NowPlayingView 全屏 sheet。TabView 的 tab bar 占据底部安全区，49pt 为
        // iOS 标准 iPhone tab bar 高度，上移让 mini bar 贴在 tab bar 上方
        //（手动验证 blocked，见 report；待 T16 确认定位）。
        .overlay(alignment: .bottom) {
            MiniNowPlayingBar(player: appModel.player) {
                showNowPlaying = true
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 49)
        }
        // Now Playing 全屏 sheet（T11，R4）。
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView(appModel: appModel, player: appModel.player)
        }
        .alert("导入失败", isPresented: importErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(appModel.importError ?? "")
        }
        // 保存失败 alert（F3，错误绝不静默）：加入歌单 / 新建歌单 / 爱的 toggle save 失败 → 这里 surface。
        .alert("保存失败", isPresented: saveErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(browser.saveError ?? LibraryBrowser.saveFailedMessage)
        }
        // 存储操作失败 alert（T8，错误绝不静默）：下载/逐出/localState 保存失败 → 这里 surface。
        .alert("存储错误", isPresented: storageErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(appModel.storageError ?? "")
        }
        // 播放失败 alert（T10，错误绝不静默）：播放/队列持久化失败 → 这里 surface。
        .alert("播放错误", isPresented: playerErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(appModel.playerError ?? "")
        }
    }

    private var importErrorShown: Binding<Bool> {
        Binding(
            get: { appModel.importError != nil },
            set: { if !$0 { appModel.importError = nil } }
        )
    }

    private var saveErrorShown: Binding<Bool> {
        Binding(
            get: { browser.saveError != nil },
            set: { if !$0 { browser.saveError = nil } }
        )
    }

    private var storageErrorShown: Binding<Bool> {
        Binding(
            get: { appModel.storageError != nil },
            set: { if !$0 { appModel.storageError = nil } }
        )
    }

    private var playerErrorShown: Binding<Bool> {
        Binding(
            get: { appModel.playerError != nil },
            set: { if !$0 { appModel.playerError = nil } }
        )
    }
}

// MARK: - 共享 toolbar（T6 导入按钮，四个 tab 各挂一份）

extension View {
    /// T6 导入表面：toolbar"导入"按钮（ImportButton 原样复用，行为不变）。
    func importToolbar(appModel: AppModel) -> some View {
        toolbar {
            ToolbarItem(placement: .primaryAction) {
                ImportButton { stagedURLs in
                    await appModel.importPickedFiles(stagingURLs: stagedURLs)
                }
            }
        }
    }
}
