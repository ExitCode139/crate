import SwiftUI

/// 歌曲 tab（T7）：全部 track + 搜索。
/// 搜索范围 = 标题 / 艺术家 / 文件夹路径；即时过滤（.searchable 每键触发，无按钮）。
struct TracksListView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser
    @State private var searchText = ""

    private var filteredTracks: [Track] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return browser.tracks }
        return browser.tracks.filter { track in
            track.displayTitle.lowercased().contains(query)
                || track.displayArtist.lowercased().contains(query)
                || track.relativePath.lowercased().contains(query)
        }
    }

    var body: some View {
        NavigationStack {
            TrackList(tracks: filteredTracks, appModel: appModel, browser: browser)
                .navigationTitle("歌曲")
                .searchable(text: $searchText, prompt: "搜索标题、艺术家、路径")
                .overlay {
                    if browser.tracks.isEmpty {
                        ContentUnavailableView("曲库为空", systemImage: "music.note",
                                               description: Text("点右上角“导入”添加歌曲。"))
                    } else if filteredTracks.isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    }
                }
                // toolbar 必须挂在 NavigationStack **内部**的内容上（挂在 Stack 外层不显示，
                // 模拟器实测确认）——T6 导入按钮（裁决 7）由此保持可见。
                .importToolbar(appModel: appModel)
        }
    }
}
