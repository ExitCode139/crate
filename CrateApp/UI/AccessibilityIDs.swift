import SwiftUI

/// Accessibility 标识（自动化测试系统 Task 2）：XCUITest 选择器常量。
///
/// 约定：点分层级 `区域.元素[.动作]`；按行元素插值 trackID（规则同 `Track.rowID`
/// = `id ?? relativePath`），测试据此区分行。UITests（Task 6–8）以这些常量
/// 对应的字符串值做选择器；值改动 = 破坏测试契约，勿轻改。
enum A11yID {
    // MARK: - RootView 四个 tab（挂在 .tabItem 所在内容视图上）

    static let tabTracks = "tab.tracks"
    static let tabAlbums = "tab.albums"
    static let tabPlaylists = "tab.playlists"
    static let tabFolders = "tab.folders"

    // MARK: - 导入（四个 tab 共享 toolbar 的 ImportButton）

    static let importButton = "import.button"

    // MARK: - Track 行（TrackList；trackID 插值区分行）

    /// 行本身（行 tap = 起播；测试用此行标识定位/区分行）。
    static func trackRow(trackID: String) -> String { "track.row.\(trackID)" }

    /// 行长按菜单"爱"按钮（toggle lovedAt）。
    static func trackRowLove(trackID: String) -> String { "track.row.\(trackID).love" }

    /// 行长按菜单"播放"按钮（行 tap 起播的菜单等价项）。
    static func trackRowPlay(trackID: String) -> String { "track.row.\(trackID).play" }

    // MARK: - NowPlayingView 全屏 sheet

    static let nowPlayingLove = "nowPlaying.love"
    static let nowPlayingPlay = "nowPlaying.play"
    static let nowPlayingNext = "nowPlaying.next"
}

extension View {
    /// 挂 accessibility 标识的简写（= `.accessibilityIdentifier`）。
    func a11y(_ id: String) -> some View {
        accessibilityIdentifier(id)
    }
}
