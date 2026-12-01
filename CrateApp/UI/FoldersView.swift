import SwiftUI

/// 文件夹 tab（T7）：按 relativePath 顶层文件夹分组的 track；根目录散文件归"根目录"。
/// 搜索范围 = 文件夹路径 + 标题 / 艺术家。
struct FoldersView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser
    @State private var searchText = ""

    static let rootFolderName = "根目录"

    /// 顶层文件夹 → tracks：先按搜索过滤（文件夹路径/标题/艺术家），再分组。
    private var folderGroups: [(name: String, tracks: [Track])] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let matched: [Track]
        if query.isEmpty {
            matched = browser.tracks
        } else {
            matched = browser.tracks.filter { track in
                Self.topFolder(of: track).lowercased().contains(query)
                    || track.displayTitle.lowercased().contains(query)
                    || track.displayArtist.lowercased().contains(query)
            }
        }
        let grouped = Dictionary(grouping: matched) { Self.topFolder(of: $0) }
        return grouped
            .map { (name: $0.key, tracks: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 顶层文件夹名；relativePath 无 "/"（根目录散文件）→ "根目录"。
    private static func topFolder(of track: Track) -> String {
        guard let first = track.relativePath.split(separator: "/").first else {
            return rootFolderName
        }
        return String(first)
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(folderGroups, id: \.name) { group in
                    NavigationLink(value: group.name) {
                        HStack(spacing: 12) {
                            Image(systemName: group.name == Self.rootFolderName ? "music.note" : "folder")
                                .foregroundStyle(.secondary)
                                .frame(width: 36, height: 36)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name)
                                    .lineLimit(1)
                                Text("\(group.tracks.count) 首")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("文件夹")
            .navigationDestination(for: String.self) { folder in
                FolderDetailView(folder: folder, appModel: appModel, browser: browser)
            }
            .searchable(text: $searchText, prompt: "搜索文件夹、标题、艺术家")
            .overlay {
                if browser.tracks.isEmpty {
                    ContentUnavailableView("曲库为空", systemImage: "folder",
                                           description: Text("点右上角“导入”添加歌曲。"))
                } else if folderGroups.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                }
            }
            // toolbar 必须挂在 NavigationStack 内部（外层不显示，实测确认）——T6 导入按钮（裁决 7）。
            .importToolbar(appModel: appModel)
        }
    }
}

/// 文件夹详情：该文件夹下（含嵌套子文件夹）的全部 track。
struct FolderDetailView: View {
    let folder: String
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser

    private var tracks: [Track] {
        browser.tracks.filter { track in
            track.relativePath == folder || track.relativePath.hasPrefix(folder + "/")
        }
    }

    var body: some View {
        TrackList(tracks: tracks, appModel: appModel, browser: browser)
            .navigationTitle(folder)
    }
}
