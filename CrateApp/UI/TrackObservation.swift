import CoreData
import Foundation

/// KVO → ObservableObject 桥（自动化测试系统 Task 8，BLOCKED 裁决 1 修复）。
///
/// 问题：TrackRow 持 `let track: Track`（普通引用——NSManagedObject 不 conform
/// ObservableObject，无 objectWillChange）+ `List(tracks, id: \.rowID)` 稳定身份。
/// 元数据编辑后（DidSave → LibraryBrowser.refresh() 重 fetch **同一批实例**），
/// SwiftUI 判定行输入未变 → 跳过 TrackRow.body → 旧标题会话内冻结；切 tab 往返 /
/// 下拉刷新同路径不救，仅重启生效（task-8-report 实证：sqlite 已持久化新标题，
/// a11y 树 10s+ 仍旧标题）。
///
/// 机制：NSManagedObject 的 @NSManaged 属性 KVO-compliant——探针实证
/// （KVOProbeTests，2026-12-11）：KVO 通知在 **set 时同步触发**（save 不重发），
/// 投递在变更线程（主上下文写入 = main）。本桥观察行展示相关属性，变更即发
/// objectWillChange → 所属 TrackRow 重求值 body → 读到最新值。
/// TrackInfoSheet 每改即 save（其 set 先行触发 KVO），保存时机的观察信号被覆盖。
///
/// 硬约束（裁决 1①）：行身份（`id: \.rowID`）与 a11y 标识（`track.row.<uuid>`）
/// 不受影响——本桥只加观察，不动身份，无 identity churn。
final class TrackObservation: ObservableObject {

    private var observations: [NSKeyValueObservation] = []

    init(_ track: Track) {
        // 观察集 = TrackRow.body 读取集：displayTitle(title ?? fileName) /
        // displayArtist(artist) / coverArtData（封面）/ lovedAt（心形徽标）/
        // localState（状态徽标 + missing 置灰）/ duration（m:ss）。
        // album/year/genre/replayGainDB 行内不展示（TrackInfoSheet 只读行由 binding
        // 自驱动）→ 不观察（TrackObservationTests 钉死观察范围）。
        observations = [
            track.observe(\.title, options: [.new]) { [weak self] _, _ in self?.onChange() },
            track.observe(\.fileName, options: [.new]) { [weak self] _, _ in self?.onChange() },
            track.observe(\.artist, options: [.new]) { [weak self] _, _ in self?.onChange() },
            track.observe(\.coverArtData, options: [.new]) { [weak self] _, _ in self?.onChange() },
            track.observe(\.lovedAt, options: [.new]) { [weak self] _, _ in self?.onChange() },
            track.observe(\.localState, options: [.new]) { [weak self] _, _ in self?.onChange() },
            track.observe(\.duration, options: [.new]) { [weak self] _, _ in self?.onChange() },
        ]
    }

    /// KVO 回调落在变更线程（探针实证：主上下文写入 = main）；objectWillChange 必须
    /// 主线程发送 → 非主线程变更派发主线程（防御：未来若有后台上下文合并写入）。
    private func onChange() {
        if Thread.isMainThread {
            objectWillChange.send()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
    }

    deinit {
        for observation in observations {
            observation.invalidate()
        }
    }
}
