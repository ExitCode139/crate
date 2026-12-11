import AVKit
import SwiftUI

// MARK: - Now Playing 全屏视图（T11，R4）

/// Now Playing 全屏 sheet（T11，R4）：大封面（复用 TrackCoverView）/ 标题-艺人 /
/// 可拖 seek bar / prev-play-next / shuffle + repeat 切换（带状态指示）/ 心形收藏 / AirPlay。
///
/// 进度显示：1s 本地 tick 驱动（T10 锁定协议面无 time observer，PlayerCoordinator 的
/// @Published 只含队列状态、不含播放位置）；seek 拖动中 tick 不覆盖本地值（R2，防 UI 抖动），
/// 松手才 commit seek。
struct NowPlayingView: View {
    @ObservedObject var appModel: AppModel
    @ObservedObject var player: PlayerCoordinator

    @Environment(\.dismiss) private var dismiss

    /// seek 拖动中（R2：拖动中本地值不被 tick 覆盖，松手才 commit）。
    @State private var isScrubbing = false
    @State private var scrubTime: TimeInterval = 0
    /// 非拖动中的进度显示值（本地 1s tick 刷新）。
    @State private var displayTime: TimeInterval = 0
    /// 当前曲目（currentTrackID 变化时 refetch；封面/标题/心形状态来源）。
    @State private var currentTrack: Track?
    @State private var isLoved = false

    /// 本地进度 tick：主 run loop `.common` 模式，1s 一次。
    private let timeTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                // 大封面（复用 TrackCoverView；无曲目/无封面 → 占位）。
                TrackCoverView(data: currentTrack?.coverArtData, size: 280)
                    .shadow(radius: 8)

                // 标题 - 艺人。
                VStack(spacing: 4) {
                    Text(currentTrack?.displayTitle ?? "未在播放")
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                    Text(currentTrack?.displayArtist ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                // 可拖 seek bar（R2：拖动中不覆盖，松手 commit）。
                VStack(spacing: 4) {
                    Slider(
                        value: seekBinding,
                        in: seekRange,
                        onEditingChanged: { editing in
                            if editing {
                                isScrubbing = true
                                scrubTime = player.currentTime
                            } else {
                                isScrubbing = false
                                player.seek(to: scrubTime)
                                // 立即与 commit 值对齐，不等下一个 tick。
                                displayTime = scrubTime
                            }
                        }
                    )
                    HStack {
                        Text(formatTime(isScrubbing ? scrubTime : displayTime))
                        Spacer()
                        Text(formatTime(player.duration ?? 0))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                // prev / play / next。
                HStack(spacing: 40) {
                    Button {
                        player.skipBackward()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.title)
                    }
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 56))
                    }
                    .a11y(A11yID.nowPlayingPlay)
                    Button {
                        player.skipForward()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title)
                    }
                    .a11y(A11yID.nowPlayingNext)
                }
                .disabled(player.state.currentTrackID == nil)

                // shuffle + repeat 切换（带状态指示：着色 + 符号变体）。
                HStack(spacing: 40) {
                    Button {
                        player.toggleShuffle()
                    } label: {
                        Image(systemName: "shuffle")
                            .symbolVariant(player.state.shuffleOn ? .fill : .none)
                            .foregroundStyle(player.state.shuffleOn ? Color.accentColor : .secondary)
                    }
                    Button {
                        player.cycleRepeat()
                    } label: {
                        Image(systemName: player.state.repeatMode == .one ? "repeat.1" : "repeat")
                            .foregroundStyle(player.state.repeatMode == .off ? .secondary : Color.accentColor)
                    }
                }
                .font(.title3)
                .disabled(player.state.currentTrackID == nil)

                Spacer(minLength: 0)

                // 心形收藏 + AirPlay。
                HStack(spacing: 48) {
                    Button(action: toggleLove) {
                        Image(systemName: isLoved ? "heart.fill" : "heart")
                            .font(.title2)
                            .foregroundStyle(isLoved ? .red : .primary)
                    }
                    // Task 2：爱按钮标识（UI 测试选择器）。
                    .a11y(A11yID.nowPlayingLove)
                    .disabled(currentTrack == nil)

                    AirPlayPickerView()
                        .frame(width: 44, height: 44)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // ⚠️ SDK 已知坑（T11 裁决 R4，T6 同款实测）：.toolbar 必须挂在 NavigationStack
            // **内部**的内容上，挂在外层不渲染。
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("正在播放")
                        .font(.headline)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        // 本地 1s tick 刷新进度显示（R2：拖动中不覆盖）。
        .onReceive(timeTick) { _ in
            if !isScrubbing {
                displayTime = player.currentTime
            }
        }
        // currentTrackID 变化（含首次出现）→ refetch 当前曲目（封面/标题/心形状态）。
        .task(id: player.state.currentTrackID) {
            if let trackID = player.state.currentTrackID {
                currentTrack = player.track(withID: trackID)
            } else {
                currentTrack = nil
            }
            isLoved = currentTrack?.lovedAt != nil
            displayTime = player.currentTime
        }
    }

    // MARK: - 内部

    /// 非拖动中读 displayTime（tick 驱动）；拖动中读/写 scrubTime（松手才 commit，R2）。
    private var seekBinding: Binding<TimeInterval> {
        Binding(
            get: { isScrubbing ? scrubTime : displayTime },
            set: { scrubTime = $0 }
        )
    }

    /// duration 未定（nil/0）→ 下限 1 防退化区间，Slider 停在起点。
    private var seekRange: ClosedRange<TimeInterval> {
        0...max(player.duration ?? 0, 1)
    }

    /// R5：心形收藏 = toggle lovedAt + save；失败复用 storageError 通道
    /// （语义 = 持久化失败，T7 toggleLove 同款；文案含原因）。
    private func toggleLove() {
        guard let track = currentTrack else { return }
        track.lovedAt = track.lovedAt == nil ? Date() : nil
        isLoved = track.lovedAt != nil
        do {
            try appModel.mainContext.save()
        } catch {
            appModel.storageError = "收藏操作失败：\(error.localizedDescription)"
        }
    }

    /// m:ss（同 Track.formattedDuration 格式）。
    private func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

// MARK: - Mini now-playing bar（T11，R4）

/// 列表底部 mini now-playing bar（T11，R4）：RootView 底部 overlay 承载，
/// currentTrackID != nil 时显示；整条 tap → 打开 NowPlayingView 全屏 sheet。
struct MiniNowPlayingBar: View {
    @ObservedObject var player: PlayerCoordinator

    /// tap 回调（RootView 打开全屏 sheet）。
    var onOpen: () -> Void

    @State private var currentTrack: Track?

    var body: some View {
        if player.state.currentTrackID != nil {
            HStack(spacing: 10) {
                TrackCoverView(data: currentTrack?.coverArtData, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(currentTrack?.displayTitle ?? "")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                    Text(currentTrack?.displayArtist ?? "未知艺术家")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            // currentTrackID 变化（含首次出现）→ refetch（封面/标题）。
            .task(id: player.state.currentTrackID) {
                if let trackID = player.state.currentTrackID {
                    currentTrack = player.track(withID: trackID)
                } else {
                    currentTrack = nil
                }
            }
        }
    }
}

// MARK: - AirPlay（T11，R4）

/// AirPlay 路由选择器（T11，R4）：AVRoutePickerView 的 SwiftUI 包装。
struct AirPlayPickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        AVRoutePickerView()
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
