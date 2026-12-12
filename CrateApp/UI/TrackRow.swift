import SwiftUI

// MARK: - Track 展示辅助（UI 层计算属性）

extension Track {
    /// 行身份（ForEach id: 用）。Track.id 是可选 String，实体本身不做 Identifiable。
    var rowID: String { id ?? relativePath }

    var displayTitle: String { title ?? fileName }

    var displayArtist: String { artist ?? "未知艺术家" }

    /// 时长 m:ss（行 + TrackInfoSheet 只读行）。
    var formattedDuration: String {
        guard let seconds = duration?.doubleValue, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    /// 文件大小（人类可读；删除确认对话框必显示，裁决 3）。
    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize.int64Value, countStyle: .file)
    }

    /// ReplayGain 显示（T12，R6）：未分析 → "—"。
    var formattedReplayGain: String {
        replayGainDB.map { String(format: "%+.1f dB", $0.doubleValue) } ?? "—"
    }
}

// MARK: - 封面

/// 封面展示（track 行 / 专辑行 / 信息 sheet 共用）；无封面数据时占位。
struct TrackCoverView: View {
    let data: Data?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - 行

/// track 行（T7）：封面 + 标题/艺术家 + 本地状态徽标 + 时长。
///
/// 裁决 1：missing 行**置灰但可点**——只降 opacity、不 disabled，点开看"文件缺失"说明。
struct TrackRow: View {
    let track: Track
    /// KVO → ObservableObject 桥（Task 8 裁决 1）：行展示相关属性变更 → objectWillChange
    /// → 本视图重求值 body。修复元数据编辑后会话内冻结（稳定行身份 + 同引用入参 →
    /// SwiftUI 跳过 body；机制与实证见 TrackObservation 注释）。行身份 / a11y 标识不变。
    @StateObject private var observation: TrackObservation

    init(track: Track) {
        self.track = track
        // StateObject(wrappedValue:) 为 autoclosure thunk——仅该行身份首次渲染时构造，
        // List 重求值（如每次保存后的 browser.refresh()）不重建观察。
        _observation = StateObject(wrappedValue: TrackObservation(track))
    }

    var body: some View {
        HStack(spacing: 12) {
            TrackCoverView(data: track.coverArtData)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(track.displayTitle)
                        .lineLimit(1)
                    if track.lovedAt != nil {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
                Text(track.displayArtist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            let state = track.localStateValue
            if state != .onDevice {
                // 裁决 1 徽标标签：在设备上 / 下载中 / 按需 / 缺失
                Text(state.badge)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
            Text(track.formattedDuration)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .opacity(track.localStateValue == .missing ? 0.45 : 1)
    }
}

// MARK: - 可复用 track 列表（四个 tab 共用）

/// track 列表组件（T7；T11 接入播放）：行 tap 起播 + 长按菜单（T11 播放三项 + 裁决 4 四项）
/// + 信息 sheet + 加入歌单 sheet + 删除确认。
/// 歌曲/专辑/歌单/文件夹四个 tab 的列表都用它，交互行为一处定义。
struct TrackList: View {
    let tracks: [Track]
    @ObservedObject var appModel: AppModel
    @ObservedObject var browser: LibraryBrowser

    /// sheet(item:) 要求 Identifiable；Track.id 可选，用包装承载。
    private struct Selection: Identifiable {
        let track: Track
        var id: String { track.rowID }
    }

    @State private var infoSelection: Selection?
    @State private var addToPlaylistSelection: Selection?
    @State private var deleteTarget: Selection?
    @State private var deleteError: String?

    var body: some View {
        List(tracks, id: \.rowID) { track in
            TrackRow(track: track)
                .contentShape(Rectangle())
                // Task 2：行标识（trackID 插值区分行；行 tap = 起播）。
                .a11y(A11yID.trackRow(trackID: track.rowID))
                // T11（R3）：行 tap 起播（track.id nil → no-op）；信息 sheet 移入长按菜单"信息"。
                .onTapGesture { playNow(track) }
                // T11（R3）：顶部插入 3 个播放项（播放 / 加入队列 / 下一首播放）；
                // 既有四项（裁决 4）保序不变：信息 / 加入歌单 / 爱（toggle lovedAt）/ 删除。
                .contextMenu {
                    Button {
                        playNow(track)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                    .a11y(A11yID.trackRowPlay(trackID: track.rowID))
                    Button {
                        guard let id = track.id else { return }
                        appModel.player.enqueue(trackIDs: [id])
                    } label: {
                        Label("加入队列", systemImage: "plus.circle")
                    }
                    Button {
                        guard let id = track.id else { return }
                        appModel.player.playNext(trackID: id)
                    } label: {
                        Label("下一首播放", systemImage: "arrow.forward.to.line")
                    }
                    Divider()
                    Button {
                        infoSelection = Selection(track: track)
                    } label: {
                        Label("信息", systemImage: "info.circle")
                    }
                    Button {
                        addToPlaylistSelection = Selection(track: track)
                    } label: {
                        Label("加入歌单", systemImage: "text.badge.plus")
                    }
                    Button {
                        toggleLove(track)
                    } label: {
                        Label(track.lovedAt == nil ? "爱" : "取消爱",
                              systemImage: track.lovedAt == nil ? "heart" : "heart.slash")
                    }
                    // Task 2：爱按钮标识（trackID 插值）。
                    .a11y(A11yID.trackRowLove(trackID: track.rowID))
                    Divider()
                    Button(role: .destructive) {
                        deleteTarget = Selection(track: track)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
        }
        .sheet(item: $infoSelection) { selection in
            TrackInfoSheet(track: selection.track, browser: browser)
        }
        .sheet(item: $addToPlaylistSelection) { selection in
            AddToPlaylistSheet(track: selection.track, browser: browser)
        }
        // 删除确认（裁决 3）：对话框必须显示 fileSize。
        .confirmationDialog(
            "删除歌曲？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) { performDelete() }
            Button("取消", role: .cancel) { }
        } message: {
            if let target = deleteTarget?.track {
                Text("《\(target.displayTitle)》（\(target.formattedSize)）。文件将移入废纸篓，曲库记录一并删除。")
            }
        }
        // 删除失败显式报错（不静默；此时记录仍保留，可重试）。
        .alert("删除失败", isPresented: deleteErrorShown) {
            Button("好", role: .cancel) { }
        } message: {
            Text(deleteError ?? "")
        }
        .refreshable { browser.refresh() }
    }

    private var deleteErrorShown: Binding<Bool> {
        Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )
    }

    /// T11（R3）：行 tap / 菜单"播放" → playNow 立即起播（track.id nil → no-op，不 trap）。
    private func playNow(_ track: Track) {
        guard let id = track.id else { return }
        appModel.player.playNow(trackID: id)
    }

    /// 裁决 4："爱" = toggle lovedAt（有 → 取消，无 → 设为现在）。
    /// 错误绝不静默（F3）：save 失败 → browser.saveError（RootView 的 alert surface 给用户）。
    private func toggleLove(_ track: Track) {
        track.lovedAt = track.lovedAt == nil ? Date() : nil
        do {
            try browser.context.save()
        } catch {
            browser.saveError = LibraryBrowser.saveFailedMessage
        }
    }

    private func performDelete() {
        defer { deleteTarget = nil }
        guard let track = deleteTarget?.track else { return }
        do {
            try TrackDeleter.delete(
                track: track,
                fileURL: browser.fileURL(for: track),
                context: browser.context
            )
            // 成功后 DidSave 通知自动触发 browser.refresh()。
        } catch {
            deleteError = error.localizedDescription
        }
    }
}
