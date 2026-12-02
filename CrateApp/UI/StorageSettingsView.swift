import SwiftUI

/// 存储设置（T8，R10 四块）：
/// a. 总占用 = on-device track 的 fileSize 和（非在设备的不计）；
/// b. 歌单级"保留在设备"开关（仅用户歌单 isSmart==false；持久化 UserDefaults，R4）；
/// c. 批量："全部下载到设备" / "删除本地副本释放空间"（R5：evict 唯一入口，绝不 removeItem）；
/// d. 固定文案：系统"优化储存空间"可能逐出本地副本，App 自动恢复。
///
/// 入口（R9）：FoldersView NavigationStack **内部** toolbar 齿轮 → 本 sheet。
/// 空库零态（无 track / 无用户歌单）：总占用 0、无开关行、批量操作 no-op，绝不 crash。
struct StorageSettingsView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser
    @Environment(\.dismiss) private var dismiss

    /// 保留歌单集合的本地镜像（onAppear 从 tracker 同步；开关经 setKeptOnDevice 写回后同步）。
    /// UserDefaults 非 @Published 源，镜像由本视图自行维护（v1 单 sheet 场景足够）。
    @State private var keptPlaylistIDs: Set<String> = []

    /// 总占用（R10 a）：只统计实况在设备（localState == onDevice）的 track，单位字节。
    private var onDeviceBytes: Int64 {
        browser.tracks
            .filter { $0.localStateValue == .onDevice }
            .reduce(Int64(0)) { $0 + $1.fileSize.int64Value }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("总占用") {
                        Text(ByteCountFormatter.string(fromByteCount: onDeviceBytes, countStyle: .file))
                    }
                }
                Section("保留在设备上") {
                    if browser.userPlaylists.isEmpty {
                        Text("暂无用户歌单")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(browser.userPlaylists, id: \.rowID) { playlist in
                            Toggle(playlist.name, isOn: keptBinding(for: playlist))
                        }
                    }
                }
                Section("批量操作") {
                    Button("全部下载到设备") {
                        appModel.localStateTracker.downloadAllToDevice()
                    }
                    Button("删除本地副本释放空间", role: .destructive) {
                        appModel.localStateTracker.evictAllLocalCopies()
                    }
                }
                Section {
                    // R10 d 固定文案（逐出可恢复的说明）。
                    Text("系统“优化储存空间”功能可能会逐出本地副本以节省空间；App 在启动或回到前台时会自动重新下载“保留在设备上”歌单中的曲目。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("存储")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear {
            keptPlaylistIDs = appModel.localStateTracker.keptPlaylistIDs()
        }
    }

    private func keptBinding(for playlist: Playlist) -> Binding<Bool> {
        Binding(
            get: { keptPlaylistIDs.contains(playlist.rowID) },
            set: { newValue in
                appModel.localStateTracker.setKeptOnDevice(playlistRowID: playlist.rowID, kept: newValue)
                if newValue {
                    keptPlaylistIDs.insert(playlist.rowID)
                } else {
                    keptPlaylistIDs.remove(playlist.rowID)
                }
            }
        )
    }
}
