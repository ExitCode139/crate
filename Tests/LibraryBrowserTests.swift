import XCTest
import CoreData
@testable import CrateApp

/// LibraryBrowser 变更路径测试（T7 Fix round 1 / F1）：
/// add 幂等——同一 track 对同一歌单 add 两次 → 只有 1 个 PlaylistItem。
/// setUp 模式复制 TrackDeleterTests：makeTestingStack()；
/// LibraryBrowser 走 init(context:) 测试缝（AppModel 持有生产 CloudKit 单例，不可在测试里构造）。
@MainActor
final class LibraryBrowserTests: XCTestCase {

    private var controller: PersistenceController!
    private var browser: LibraryBrowser!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        browser = LibraryBrowser(context: controller.mainContext)
    }

    override func tearDown() async throws {
        browser = nil
        controller = nil
        try await super.tearDown()
    }

    // MARK: - 钉死用例（F1）

    /// 同一 (playlist, track) add 两次 → 只有 1 个 PlaylistItem（重复点选 / 跨 session 再加不产生重复行）。
    func test_addSameTrackToSamePlaylistTwice_createsSingleItem() throws {
        let context = browser.context
        let track = insertTrack(relativePath: "Beatles - Song.m4a")
        let playlist = insertPlaylist(name: "测试歌单")

        browser.add(track: track, to: playlist)
        browser.add(track: track, to: playlist) // 重复加入 → 幂等跳过

        let request = NSFetchRequest<PlaylistItem>(entityName: "PlaylistItem")
        request.predicate = NSPredicate(format: "playlist == %@ AND track == %@", playlist, track)
        XCTAssertEqual(try context.count(for: request), 1,
                       "同一 track 对同一歌单 add 两次不应产生第二个 PlaylistItem")
    }

    // MARK: - Helpers

    private func insertTrack(relativePath: String) -> Track {
        let context = browser.context
        let track = Track(context: context)
        track.id = UUID().uuidString
        track.title = relativePath
        track.fileName = (relativePath as NSString).lastPathComponent
        track.format = (relativePath as NSString).pathExtension
        track.fileSize = NSNumber(value: 5)
        track.localState = "onDevice"
        track.relativePath = relativePath
        track.addedAt = Date()
        try? context.save()
        return track
    }

    private func insertPlaylist(name: String) -> Playlist {
        let context = browser.context
        let playlist = Playlist(context: context)
        playlist.id = UUID().uuidString
        playlist.name = name
        playlist.isSmart = NSNumber(value: false)
        playlist.createdAt = Date()
        try? context.save()
        return playlist
    }
}
