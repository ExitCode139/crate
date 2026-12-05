import XCTest
import CoreData
import Intents
import UIKit
@testable import CrateApp

/// T15（R7 钉死 +2：95 → 97）：Track → INMediaItem 映射 + 本地搜索映射测试。
///
/// SDK 查证缺口披露（INMediaItem.h / INMediaUserContext.h / INPlayMediaIntent.h 实证）：
/// - 本 SDK INMediaItem 指定初始化器仅 identifier/title/type/artwork/artist——**无 duration**
///   → R7 的 duration 字段不可断言，以 identifier + type 补足（五字段非空洞）。
/// - INMediaUserContext 仅 subscriptionStatus + numberOfLibraryItems——playbackRate/mediaKind
///   不存在于本 SDK（refresh/becomeCurrent 不做单测断言，映射面为本测试钉死面）。
///
/// 测试栈：in-memory 容器（PersistenceController.makeTestingStack，PlayerCoordinatorTests 先例）
/// + seed Track；@MainActor 测试类（先例同 PlayerCoordinatorTests——mainContext 主线程约束）。
@MainActor
final class SiriIntentsTests: XCTestCase {

    private var controller: PersistenceController!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
    }

    override func tearDown() async throws {
        controller = nil
        try await super.tearDown()
    }

    /// R7 映射测试 1：Track → INMediaItem 非空洞断言（identifier/title/artist/artwork/type）。
    func test_mediaItemMappingFromTrack() throws {
        let track = seedTrack(id: "s1", title: "晨雨", artist: "陈述华")
        track.coverArtData = pngData()
        try controller.mainContext.save()

        let item = SiriMediaContext.mediaItem(from: track)

        XCTAssertEqual(item.identifier, "s1", "identifier = trackID")
        XCTAssertEqual(item.title, "晨雨")
        XCTAssertEqual(item.artist, "陈述华")
        XCTAssertNotNil(item.artwork, "coverArtData → INImage 映射非空洞")
        XCTAssertEqual(item.type, .music)
    }

    /// R7 映射测试 2：本地搜索（artist/title CONTAINS[c] OR）→ 结果映射非空洞。
    func test_searchTracksMapsMatches() throws {
        seedTrack(id: "s1", title: "晨雨", artist: "陈述华")
        seedTrack(id: "s2", title: "夜跑", artist: "陈述华")
        seedTrack(id: "s3", title: "晨风", artist: "李白")
        try controller.mainContext.save()

        let byArtist = SiriMediaContext.searchTracks(artist: "陈述华", title: nil, in: controller.mainContext)
        XCTAssertEqual(Set(byArtist.compactMap(\.id)), Set(["s1", "s2"]))
        let titles = byArtist.map { SiriMediaContext.mediaItem(from: $0).title }.compactMap { $0 }.sorted()
        XCTAssertEqual(titles, ["夜跑", "晨雨"], "搜索命中 → INMediaItem 映射非空洞")

        let byTitle = SiriMediaContext.searchTracks(artist: nil, title: "晨风", in: controller.mainContext)
        XCTAssertEqual(byTitle.count, 1)
        XCTAssertEqual(byTitle.first?.id, "s3")

        // 空输入 → 不发搜索，诚实返回 []。
        XCTAssertTrue(SiriMediaContext.searchTracks(artist: nil, title: nil, in: controller.mainContext).isEmpty)
    }

    // MARK: - helpers（seed 先例沿用 PlayerCoordinatorTests）

    @discardableResult
    private func seedTrack(id: String, title: String, artist: String) -> Track {
        let track = Track(context: controller.mainContext)
        track.id = id
        track.title = title
        track.artist = artist
        track.fileName = "\(id).mp3"
        track.format = "mp3"
        track.fileSize = NSNumber(value: 5)
        track.localState = "onDevice"
        track.relativePath = "\(id).mp3"
        track.addedAt = Date()
        return track
    }

    /// 合法 PNG 数据（1×1）——INImage(imageData:) 的输入用真实可解码数据，不用随机字节。
    private func pngData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        return renderer.pngData { _ in }
    }
}