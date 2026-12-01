import SwiftUI

/// 专辑 tab（T7）：按 album 分组的 track；搜索范围 = 专辑 / 艺术家 / 标题。
struct AlbumsView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser
    @State private var searchText = ""

    /// 专辑 → tracks：先按搜索过滤（专辑/艺术家/标题），再分组。
    private var albumGroups: [(album: String, tracks: [Track])] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let matched: [Track]
        if query.isEmpty {
            matched = browser.tracks
        } else {
            matched = browser.tracks.filter { track in
                (track.album ?? "").lowercased().contains(query)
                    || track.displayArtist.lowercased().contains(query)
                    || track.displayTitle.lowercased().contains(query)
            }
        }
        let grouped = Dictionary(grouping: matched) { $0.album ?? "未知专辑" }
        return grouped
            .map { (album: $0.key, tracks: $0.value) }
            .sorted { $0.album.localizedStandardCompare($1.album) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(albumGroups, id: \.album) { group in
                    NavigationLink(value: group.album) {
                        HStack(spacing: 12) {
                            TrackCoverView(data: group.tracks.first?.coverArtData, size: 56)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.album)
                                    .lineLimit(1)
                                Text("\(group.tracks.count) 首")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("专辑")
            .navigationDestination(for: String.self) { album in
                AlbumDetailView(album: album, appModel: appModel, browser: browser)
            }
            .searchable(text: $searchText, prompt: "搜索专辑、艺术家、标题")
            .overlay {
                if browser.tracks.isEmpty {
                    ContentUnavailableView("曲库为空", systemImage: "opticaldisc",
                                           description: Text("点右上角“导入”添加歌曲。"))
                } else if albumGroups.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            // toolbar 必须挂在 NavigationStack 内部（外层不显示，实测确认）——T6 导入按钮（裁决 7）。
            .importToolbar(appModel: appModel)
        }
    }
}

/// 专辑详情：该专辑的 track（复用 TrackList，行内交互一致）。
struct AlbumDetailView: View {
    let album: String
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser

    private var tracks: [Track] {
        browser.tracks.filter { $0.album ?? "未知专辑" == album }
    }

    var body: some View {
        TrackList(tracks: tracks, appModel: appModel, browser: browser)
            .navigationTitle(album)
    }
}
