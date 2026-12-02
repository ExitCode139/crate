import CoreData
import Foundation

/// classify 的输入：URLResourceValues 里与本地状态相关的三个字段快照（T8 裁决 R3）。
///
/// Deviation（report 记录）：本 SDK（iOS 26.2）`URLResourceValues()` 的公开 init 存在但
/// 属性全部 **get-only**（探针 t8-vals 实证 "is a get-only property"）→ 无法按 brief 原样
/// 构造 `URLResourceValues` 入参做无 iCloud 单测；抽这三个字段成值类型，4 条规则与
/// "测试必须无 iCloud 可构造" 的约束完整保留。
struct UbiquitousProbe: Equatable {
    var isUbiquitous: Bool
    var isDownloading: Bool
    var downloadStatus: URLUbiquitousItemDownloadingStatus?
}

/// 本地状态跟踪器（T8）：以文件系统实况为准探测 track 状态、写 localState、
/// 保留在设备（startDownloadingUbiquitousItem）、删除本地副本（evictUbiquitousItem）、
/// 前景恢复（reconcile）。
///
/// 写权限分界（裁决 R7）：T5 Indexer 管 onDevice（插入 :120）/ missing（reconcile :81），
/// **T5 代码不动**；T8 管 .downloading（发起下载时）/ .onDevice（确认下载完成时）/
/// .onDemand（逐出时）的写回。
///
/// 所有权（裁决 R11）：AppModel（@MainActor）持有；libraryRootURL 未解析（.ready 前）时
/// 所有入口优雅 no-op，绝不 trap。
@MainActor
final class LocalStateTracker {

    private let context: NSManagedObjectContext
    private var libraryRootURL: URL?
    private let onStorageError: (String) -> Void
    private let fileManager = FileManager.default

    /// 保留在设备的用户歌单 rowID 集（裁决 R4：UserDefaults，per-device 缓存态，
    /// 仅 isSmart==false 的歌单入集；零 CloudKit schema 风险）。
    private static let keptPlaylistIDsKey = "crate.keptOnDevicePlaylistIDs"

    init(mainContext: NSManagedObjectContext, onStorageError: @escaping (String) -> Void) {
        self.context = mainContext
        self.onStorageError = onStorageError
    }

    /// AppModel 在 start() 成功解析曲库根后调用；此前所有入口 no-op（R11）。
    func setLibraryRootURL(_ url: URL) {
        libraryRootURL = url
    }

    // MARK: - 探测（R2 签名钉死，T13 PrefetchService 消费，零 drift）

    private static let probeKeys: Set<URLResourceKey> = [
        .isUbiquitousItemKey,
        .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemDownloadingStatusKey,
    ]

    /// track 本地文件的实况状态。
    /// **永不 throw**（R3 gap）：root 未解析 / URL 不存在 / resourceValues 查询失败
    /// → `probe(for:)` 返回 nil → `(.missing, nil)`。查询失败是罕见错误路径；
    /// keepOnDevice 对 .missing 经 error sink 上报（绝不静默），播放路径不受影响
    ///（T10/T12 ensureAvailable 兜底）。
    ///
    /// progress v1 恒为 nil（R12 记录）：`NSURLUbiquitousItemPercentDownloadedKey` 已
    /// API_DEPRECATED、Swift 表面移除；唯一剩余进度途径是 NSMetadataQuery——R6 禁止
    /// 第二个查询，故保留 Optional 签名（T13 零 drift）但 v1 不供值。
    func state(for relativePath: String) -> (state: TrackLocalState, progress: Double?) {
        guard let probe = probe(for: relativePath) else {
            return (.missing, nil)
        }
        return (Self.classify(probe: probe), nil)
    }

    // MARK: - classify（R3 纯函数，4 规则；规则顺序即优先级）

    /// 1. 非 ubiquitous 本地文件 → .onDevice（本地文件，无云端状态可言，R3 补规则）；
    /// 2. 正在下载 → .downloading；
    /// 3. ubiquitous + 已下载/最新（.downloaded/.current）→ .onDevice；
    /// 4. ubiquitous + 未下载（云占位，.notDownloaded）/ nil / 未知值 → .onDemand。
    ///
    /// 注：本 SDK 的 `URLUbiquitousItemDownloadingStatus` 是 NS_TYPED_ENUM（NSString 包装，
    /// 非封闭 enum）→ switch 必须带 default；未知值按"未下载"保守处理。
    static func classify(probe: UbiquitousProbe) -> TrackLocalState {
        guard probe.isUbiquitous else { return .onDevice }
        if probe.isDownloading { return .downloading }
        switch probe.downloadStatus {
        case .downloaded, .current:
            return .onDevice
        default:   // .notDownloaded / nil / 未知值
            return .onDemand
        }
    }

    /// 直接文件探测（nil = 文件不在盘上 / root 未解析）。
    private func probe(for relativePath: String) -> UbiquitousProbe? {
        guard let root = libraryRootURL else { return nil }
        let url = root.appendingPathComponent(relativePath)
        guard fileManager.fileExists(atPath: url.path),
              let values = try? url.resourceValues(forKeys: Self.probeKeys) else {
            return nil
        }
        return UbiquitousProbe(
            isUbiquitous: values.isUbiquitousItem ?? false,
            isDownloading: values.ubiquitousItemIsDownloading ?? false,
            downloadStatus: values.ubiquitousItemDownloadingStatus
        )
    }

    // MARK: - 保留在设备（R2 签名钉死）

    /// 把给定 relativePaths 下载到本地。**外部同步调用**；
    /// `startDownloadingUbiquitousItem(at:)` 本身是系统异步下载（调用即返回，下载后台进行），
    /// 即"fire-async-internal"（R2）。
    ///
    /// 幂等：已在下载 / 已在设备上 → 跳过；文件缺失 → 报错 surface（本地副本已整体消失，
    /// 无法重下；不 crash，继续处理其余项）。
    func keepOnDevice(relativePaths: [String]) {
        guard let root = libraryRootURL else { return }   // R11：root 未解析 → no-op
        for relativePath in relativePaths {
            switch state(for: relativePath).state {
            case .downloading, .onDevice:
                continue
            case .missing:
                onStorageError("恢复失败：\(relativePath) 的本地文件已缺失，无法重新下载")
                continue
            case .onDemand:
                break
            }
            let url = root.appendingPathComponent(relativePath)
            do {
                try fileManager.startDownloadingUbiquitousItem(at: url)
                writeLocalState(.downloading, relativePath: relativePath)
            } catch {
                onStorageError("下载失败：\(relativePath)（\(error.localizedDescription)）")
            }
        }
    }

    // MARK: - 批量操作（R10 c）

    /// "全部下载到设备"：对全部非 on-device track 调 keepOnDevice（幂等；missing 项逐个报错）。
    func downloadAllToDevice() {
        guard libraryRootURL != nil else { return }
        let candidates = fetchAllTracks()
            .filter { $0.localStateValue != .onDevice }
            .map(\.relativePath)
        keepOnDevice(relativePaths: candidates)
    }

    /// "删除本地副本释放空间"（裁决 R5）：**唯一**释放入口 = `evictUbiquitousItem(at:)`，
    /// 只对 ubiquitous 的在设备文件生效；非 ubiquitous 文件无云端副本、无可逐出对象，
    /// **绝不 removeItem/trashItem**（那会连云端一起删，不可恢复）。
    ///
    /// 逐出是系统异步行为；完成后盘上留云占位 → 状态读作 .onDemand（非 .missing）。
    /// 这里先行写 .onDemand 给徽标即时反馈；实况以 reconcile / 重索引为准（R7 分界内）。
    func evictAllLocalCopies() {
        guard let root = libraryRootURL else { return }
        var failed = 0
        for track in fetchAllTracks() {
            guard state(for: track.relativePath).state == .onDevice,
                  let probe = probe(for: track.relativePath),
                  probe.isUbiquitous else {
                continue   // 不在设备 / 文件已不在 / 非 ubiquitous（无可逐出，绝不 removeItem）
            }
            let url = root.appendingPathComponent(track.relativePath)
            do {
                try fileManager.evictUbiquitousItem(at: url)
                writeLocalState(.onDemand, relativePath: track.relativePath)
            } catch {
                failed += 1
            }
        }
        if failed > 0 {
            onStorageError("删除本地副本失败（\(failed) 项），请稍后重试")
        }
    }

    // MARK: - 恢复路径（R6：piggyback 既有触发点，禁止第二个 NSMetadataQuery / 轮询 timer）

    /// 前景恢复（AppModel.handleForeground 调用）：
    /// (a) 在途下载：Core Data 仍标 .downloading 的 track → 探测实况，已完成 → 写 .onDevice
    ///     （R7：下载完成的 .onDevice 写回归 T8）；
    /// (b) 保留歌单：被逐出（.onDemand）/ 缺失（.missing）的曲目经 keepOnDevice 重新下载
    ///     （幂等；missing 项经其内部报错 surface）。
    ///
    /// v1 下载完成检测仅靠本路径（无独立进度查询，见 state(for:) 的 progress 注释）。
    func reconcile() {
        guard libraryRootURL != nil else { return }
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "localState == %@", TrackLocalState.downloading.rawValue)
        if let downloading = try? context.fetch(request) {
            for track in downloading where state(for: track.relativePath).state == .onDevice {
                writeLocalState(.onDevice, relativePath: track.relativePath)
            }
        }
        for playlist in keptUserPlaylists() {
            let paths = playlist.sortedTracks(in: context).map(\.relativePath)
            guard !paths.isEmpty else { continue }
            keepOnDevice(relativePaths: paths)
        }
    }

    // MARK: - 保留歌单（R4：UserDefaults）

    /// 保留在设备的用户歌单 rowID 集。
    func keptPlaylistIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.keptPlaylistIDsKey) ?? [])
    }

    /// 歌单级"保留在设备"开关（R10 b）：
    /// 开 = 入集 + 下载该歌单全部曲目；关 = **仅移出集合**（不逐出——释放空间唯一入口是
    /// 批量"删除本地副本"，R5）。
    func setKeptOnDevice(playlistRowID: String, kept: Bool) {
        var ids = keptPlaylistIDs()
        if kept { ids.insert(playlistRowID) } else { ids.remove(playlistRowID) }
        UserDefaults.standard.set(Array(ids), forKey: Self.keptPlaylistIDsKey)
        guard kept, libraryRootURL != nil else { return }
        guard let playlist = userPlaylist(withRowID: playlistRowID) else { return }
        keepOnDevice(relativePaths: playlist.sortedTracks(in: context).map(\.relativePath))
    }

    private func keptUserPlaylists() -> [Playlist] {
        let kept = keptPlaylistIDs()
        guard !kept.isEmpty else { return [] }
        let request = NSFetchRequest<Playlist>(entityName: "Playlist")
        request.predicate = NSPredicate(format: "isSmart == %@", NSNumber(value: false))
        guard let playlists = try? context.fetch(request) else { return [] }
        return playlists.filter { kept.contains($0.rowID) }
    }

    private func userPlaylist(withRowID rowID: String) -> Playlist? {
        let request = NSFetchRequest<Playlist>(entityName: "Playlist")
        request.predicate = NSPredicate(format: "isSmart == %@", NSNumber(value: false))
        return (try? context.fetch(request))?.first { $0.rowID == rowID }
    }

    // MARK: - localState 写回（R7：.downloading / 下载完成 .onDevice / 逐出 .onDemand）

    /// 按 relativePath 定位 Track 记录写 localState 并保存。
    /// 错误绝不静默（T7 F3 先例，不 try? save）：失败 → 错误 sink surface。
    private func writeLocalState(_ newState: TrackLocalState, relativePath: String) {
        let request = NSFetchRequest<Track>(entityName: "Track")
        request.predicate = NSPredicate(format: "relativePath == %@", relativePath)
        do {
            let tracks = try context.fetch(request)
            guard let track = tracks.first else { return }   // 记录已被并发删除（删除流程）→ 无需写
            track.localStateValue = newState
            try context.save()
        } catch {
            onStorageError("保存本地状态失败：\(error.localizedDescription)")
        }
    }

    private func fetchAllTracks() -> [Track] {
        let request = NSFetchRequest<Track>(entityName: "Track")
        return (try? context.fetch(request)) ?? []
    }
}
