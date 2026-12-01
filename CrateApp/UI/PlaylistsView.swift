import SwiftUI

/// 歌单 tab（T7 裁决 5）：用户歌单 + 四个智能歌单。
///
/// - 用户歌单（isSmart == false）：点开 → 该歌单 track 按 orderIndex 顺序（Playlist.sortedTracks）。
/// - 智能歌单（裁决 5）：每次显示时调 SmartPlaylistQueries.tracks(for:in:now:) **实时计算**，
///   绝不落库成 Playlist 记录。
/// 搜索范围 = 用户歌单名。
struct PlaylistsView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser
    @State private var searchText = ""

    private var filteredUserPlaylists: [Playlist] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return browser.userPlaylists }
        return browser.userPlaylists.filter { $0.name.lowercased().contains(query) }
    }

    /// 导航目标：用户歌单按 rowID 定位（刷新后对象可能换实例，id 稳定）；智能歌单按 rule。
    private enum Detail: Hashable {
        case user(String)
        case smart(SmartRule)
    }

    var body: some View {
        NavigationStack {
            List {
                if !filteredUserPlaylists.isEmpty {
                    Section("我的歌单") {
                        ForEach(filteredUserPlaylists, id: \.rowID) { playlist in
                            NavigationLink(value: Detail.user(playlist.rowID)) {
                                HStack(spacing: 12) {
                                    Image(systemName: "music.note.list")
                                        .foregroundStyle(.secondary)
                                        .frame(width: 36, height: 36)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(playlist.name)
                                            .lineLimit(1)
                                        Text("\(playlist.items?.count ?? 0) 首")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("智能歌单") {
                    ForEach(SmartRule.allCases, id: \.self) { rule in
                        NavigationLink(value: Detail.smart(rule)) {
                            Label(rule.title, systemImage: rule.icon)
                        }
                    }
                }
            }
            .navigationTitle("歌单")
            .navigationDestination(for: Detail.self) { detail in
                switch detail {
                case .user(let rowID):
                    if let playlist = browser.userPlaylists.first(where: { $0.rowID == rowID }) {
                        PlaylistDetailView(title: playlist.name,
                                           tracks: playlist.sortedTracks(in: browser.context),
                                           appModel: appModel,
                                           browser: browser)
                    } else {
                        EmptyView()
                    }
                case .smart(let rule):
                    // 裁决 5：实时计算，不落库。
                    PlaylistDetailView(title: rule.title,
                                       tracks: SmartPlaylistQueries.tracks(for: rule, in: browser.tracks, now: Date()),
                                       appModel: appModel,
                                       browser: browser)
                }
            }
            .searchable(text: $searchText, prompt: "搜索歌单")
            .overlay {
                if browser.tracks.isEmpty {
                    ContentUnavailableView("曲库为空", systemImage: "music.note.list",
                                           description: Text("点右上角“导入”添加歌曲。"))
                }
            }
            // toolbar 必须挂在 NavigationStack 内部（外层不显示，实测确认）——T6 导入按钮（裁决 7）。
            .importToolbar(appModel: appModel)
        }
    }
}

/// 歌单详情（用户/智能共用）：给定顺序的 track 列表。
struct PlaylistDetailView: View {
    let title: String
    let tracks: [Track]
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser

    var body: some View {
        TrackList(tracks: tracks, appModel: appModel, browser: browser)
            .navigationTitle(title)
    }
}
