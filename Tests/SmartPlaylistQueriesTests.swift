import XCTest
import CoreData
@testable import CrateApp

/// SmartPlaylistQueries 纯函数测试（T7 Step 1，简报钉死 4 用例）：
/// 直接构造 Track 数组（typed 插入 makeTestingStack() 后 fetch），断言四个 rule 的顺序与成员。
/// 纯函数契约：入参 [Track]，内部不碰 Core Data context（不依赖库内数据）。
@MainActor
final class SmartPlaylistQueriesTests: XCTestCase {

    /// 固定参考时间（确定性断言，不依赖墙钟）。
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var controller: PersistenceController!

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
    }

    override func tearDown() async throws {
        controller = nil
        try await super.tearDown()
    }

    // MARK: - 钉死用例（brief Step 1：四个 rule 各一个）

    /// recentlyAdded：addedAt 倒序前 50。55 条输入 → 输出 50 条，最旧的 5 条被裁掉。
    func test_recentlyAdded_top50DescendingByAddedAt() throws {
        // tag i=0 最新（addedAt = now），i=54 最旧。
        for i in 0..<55 {
            insertTrack(tag: "add-\(i)", addedAt: now.addingTimeInterval(Double(-i) * 60))
        }
        let all = fetchTracks()

        let result = SmartPlaylistQueries.tracks(for: .recentlyAdded, in: all, now: now)

        XCTAssertEqual(result.count, 50)
        XCTAssertEqual(result.map { $0.title ?? "" }, (0..<50).map { "add-\($0)" })
    }

    /// recentlyPlayed：lastPlayedAt 非空、倒序前 50。
    /// 52 条已播放（倒序）+ 3 条从未播放（nil 必须被滤掉）→ 输出 50 条已播放，且全是 played-*。
    func test_recentlyPlayed_nonNilDescendingTop50() throws {
        for i in 0..<52 {
            insertTrack(tag: "played-\(i)", lastPlayedAt: now.addingTimeInterval(Double(-i) * 60))
        }
        for i in 0..<3 {
            insertTrack(tag: "never-\(i)", lastPlayedAt: nil)
        }
        let all = fetchTracks()

        let result = SmartPlaylistQueries.tracks(for: .recentlyPlayed, in: all, now: now)

        XCTAssertEqual(result.count, 50)
        XCTAssertEqual(result.map { $0.title ?? "" }, (0..<50).map { "played-\($0)" })
    }

    /// unsorted：relativePath 无 "/"（根目录散文件）。顺序跟随输入数组（不做排序）。
    func test_unsorted_rootLevelOnlyKeepsInputOrder() throws {
        // 故意按非插入序传入，证明输出顺序 = 输入顺序。
        let inputOrder: [(tag: String, path: String)] = [
            ("root-b", "b.wav"),
            ("nested", "sub/c.mp3"),
            ("root-a", "a.mp3"),
            ("deep", "sub/deep/d.flac"),
        ]
        for spec in inputOrder {
            insertTrack(tag: spec.tag, relativePath: spec.path)
        }
        let all = fetchTracks(inOrder: inputOrder.map(\.tag))

        let result = SmartPlaylistQueries.tracks(for: .unsorted, in: all, now: now)

        XCTAssertEqual(result.map { $0.title ?? "" }, ["root-b", "root-a"])
    }

    /// loved：lovedAt 非空。顺序跟随输入数组。
    func test_loved_onlyLovedTracksKeepsInputOrder() throws {
        let inputOrder: [(tag: String, loved: Bool)] = [
            ("unloved-0", false),
            ("loved-0", true),
            ("unloved-1", false),
            ("loved-1", true),
        ]
        for spec in inputOrder {
            insertTrack(tag: spec.tag, lovedAt: spec.loved ? now.addingTimeInterval(-3600) : nil)
        }
        let all = fetchTracks(inOrder: inputOrder.map(\.tag))

        let result = SmartPlaylistQueries.tracks(for: .loved, in: all, now: now)

        XCTAssertEqual(result.map { $0.title ?? "" }, ["loved-0", "loved-1"])
    }

    // MARK: - Helpers

    /// typed 插入一条 Track 并 save。title = tag（断言直接用）；fileSize/localState 等必填项给确定值。
    private func insertTrack(
        tag: String,
        addedAt: Date? = nil,
        lastPlayedAt: Date? = nil,
        lovedAt: Date? = nil,
        relativePath: String? = nil
    ) {
        let context = controller.mainContext
        let track = Track(context: context)
        track.id = UUID().uuidString
        track.title = tag
        track.fileName = tag + ".mp3"
        track.format = "mp3"
        track.fileSize = 0
        track.localState = "onDevice"
        track.relativePath = relativePath ?? "tracks/\(tag).mp3"
        track.addedAt = addedAt ?? now
        track.lastPlayedAt = lastPlayedAt
        track.lovedAt = lovedAt
        try? context.save()
    }

    /// fetch 全部 Track（输入集合与顺序无关的 rule 用）。
    private func fetchTracks() -> [Track] {
        fetchTracks(inOrder: nil)
    }

    /// inOrder 非 nil → 按给定 title 顺序排列输入数组（验证"顺序跟随输入"的 rule）。
    private func fetchTracks(inOrder: [String]?) -> [Track] {
        let request = NSFetchRequest<Track>(entityName: "Track")
        let all = (try? controller.mainContext.fetch(request)) ?? []
        guard let inOrder else { return all }
        let byTitle = Dictionary(uniqueKeysWithValues: all.map { ($0.title ?? "", $0) })
        return inOrder.compactMap { byTitle[$0] }
    }
}
