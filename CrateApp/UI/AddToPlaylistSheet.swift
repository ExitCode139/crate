import SwiftUI

/// "加入歌单" sheet（裁决 4 最小组件）：
/// - 列出用户歌单（isSmart == false），点一下即加入（写 PlaylistItem，orderIndex 追加）；
/// - 新歌单输入框：创建用户 Playlist 并把该 track 加入（裁决 4：Playlist + PlaylistItem）。
struct AddToPlaylistSheet: View {
    let track: Track
    @ObservedObject var browser: LibraryBrowser

    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylistName = ""
    /// 已加入过的歌单（rowID）——v1 防重复加入同一歌单。
    @State private var justAdded = Set<String>()

    private var trimmedName: String {
        newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("加入已有歌单") {
                    if browser.userPlaylists.isEmpty {
                        Text("还没有歌单")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(browser.userPlaylists, id: \.rowID) { playlist in
                        Button {
                            browser.add(track: track, to: playlist)
                            justAdded.insert(playlist.rowID)
                        } label: {
                            HStack {
                                Text(playlist.name)
                                Spacer()
                                if justAdded.contains(playlist.rowID) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .disabled(justAdded.contains(playlist.rowID))
                    }
                }

                Section("新建歌单并加入") {
                    HStack {
                        TextField("歌单名称", text: $newPlaylistName)
                            .onSubmit(createPlaylist)
                        Button("创建", action: createPlaylist)
                            .disabled(trimmedName.isEmpty)
                    }
                }
            }
            .navigationTitle("加入歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func createPlaylist() {
        guard !trimmedName.isEmpty else { return }
        browser.createPlaylist(named: trimmedName, with: track)
        newPlaylistName = ""
        dismiss()
    }
}
