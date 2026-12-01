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

    let context: NSManagedObjectContext
    private let libraryRootURL: URL?
    private var observer: NSObjectProtocol?

    init(appModel: AppModel) {
        self.context = appModel.mainContext
        self.libraryRootURL = appModel.libraryRootURL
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
    func add(track: Track, to playlist: Playlist) {
        let item = PlaylistItem(context: context)
        item.id = UUID().uuidString
        item.playlist = playlist
        item.track = track
        item.orderIndex = NSNumber(value: nextOrderIndex(of: playlist))
        try? context.save()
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
            try? context.save()
        }
        return playlist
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

    init(appModel: AppModel) {
        self._appModel = ObservedObject(wrappedValue: appModel)
        self._browser = StateObject(wrappedValue: LibraryBrowser(appModel: appModel))
    }

    var body: some View {
        TabView {
            TracksListView(appModel: appModel, browser: browser)
                .tabItem { Label("歌曲", systemImage: "music.note") }
            AlbumsView(appModel: appModel, browser: browser)
                .tabItem { Label("专辑", systemImage: "opticaldisc") }
            PlaylistsView(appModel: appModel, browser: browser)
                .tabItem { Label("歌单", systemImage: "music.note.list") }
            FoldersView(appModel: appModel, browser: browser)
                .tabItem { Label("文件夹", systemImage: "folder") }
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
        .alert("导入失败", isPresented: importErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(appModel.importError ?? "")
        }
    }

    private var importErrorShown: Binding<Bool> {
        Binding(
            get: { appModel.importError != nil },
            set: { if !$0 { appModel.importError = nil } }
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
