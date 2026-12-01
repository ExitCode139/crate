import Foundation

/// 智能歌单规则（T7，简报钉死签名）：**纯函数**——入参 [Track]，内部不碰 Core Data context。
///
/// 智能歌单**每次显示时实时调用** `tracks(for:in:now:)` 计算，绝不落库成 Playlist 记录（裁决 5）。
enum SmartRule: String, CaseIterable {
    case recentlyAdded
    case recentlyPlayed
    case unsorted
    case loved

    /// 中文标题（歌单 Tab 展示）。
    var title: String {
        switch self {
        case .recentlyAdded: return "最近添加"
        case .recentlyPlayed: return "最近播放"
        case .unsorted: return "未整理"
        case .loved: return "我爱的"
        }
    }

    /// 图标（歌单 Tab 展示）。
    var icon: String {
        switch self {
        case .recentlyAdded: return "clock.arrow.circlepath"
        case .recentlyPlayed: return "clock"
        case .unsorted: return "doc.on.doc"
        case .loved: return "heart"
        }
    }
}

enum SmartPlaylistQueries {

    /// - recentlyAdded：addedAt 倒序前 50（addedAt 为 nil 的排最后）；
    /// - recentlyPlayed：lastPlayedAt 非空、倒序前 50；
    /// - unsorted：relativePath 无 "/"（根目录散文件），顺序跟随输入；
    /// - loved：lovedAt 非空，顺序跟随输入。
    ///
    /// `now` 为时间窗型规则预留（当前四个 rule 不使用——签名钉死）。
    static func tracks(for rule: SmartRule, in all: [Track], now: Date) -> [Track] {
        switch rule {
        case .recentlyAdded:
            return Array(
                all
                    .sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
                    .prefix(50)
            )
        case .recentlyPlayed:
            return Array(
                all
                    .filter { $0.lastPlayedAt != nil }
                    .sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                    .prefix(50)
            )
        case .unsorted:
            return all.filter { !$0.relativePath.contains("/") }
        case .loved:
            return all.filter { $0.lovedAt != nil }
        }
    }
}
