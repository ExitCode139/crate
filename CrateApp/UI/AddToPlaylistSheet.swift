import SwiftUI

/// "加入歌单" sheet（裁决 4 最小组件）：
/// - 列出用户歌单（isSmart == false），点一下即加入（写 PlaylistItem，orderIndex 追加；add 幂等，F1）；
/// - 已加入的歌单：sheet 打开时从 store 预载（memberRows）+ 本 session 点选（justAdded），行 disabled + 勾；
/// - 新歌单输入框：创建用户 Playlist 并把该 track 加入（裁决 4：Playlist + PlaylistItem）。
struct AddToPlaylistSheet: View {
    let track: Track
    @ObservedObject var browser: LibraryBrowser

    @Environment(\.dismiss) private var dismiss
    @State private var newPlaylistName = ""
    /// 该 track 已在其中的歌单（rowID）——sheet 打开时从 store 预载
    /// （F1：justAdded 只有 session 级记忆，跨 session 重开 sheet 会漏掉既有成员）。
    @State private var memberRows: Set<String> = []
    /// 本 sheet session 内点选加入的歌单（rowID）。
    @State private var justAdded = Set<String>()

    /// 已加入 = 预载成员 ∪ 本 session 点选。
    private var addedRows: Set<String> { memberRows.union(justAdded) }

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
                        let added = addedRows.contains(playlist.rowID)
                        Button {
                            browser.add(track: track, to: playlist)
                            justAdded.insert(playlist.rowID)
                        } label: {
                            HStack {
                                Text(playlist.name)
                                Spacer()
                                if added {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .disabled(added)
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
            .onAppear {
                // F1：预载该 track 的既有歌单成员（跨 session 去重显示）。
                memberRows = browser.memberRows(of: track)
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
