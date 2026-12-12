import XCTest

/// 自动化测试系统 Task 6：旅程 1 — 浏览 + 搜索（Phase B 首个 UI 旅程测试）。
///
/// 选择器策略（计划 Phase B 前言钉死）：优先 A11yID 常量；禁止坐标点击。
/// tab 标识挂在 .tabItem 所在内容视图上（RootView）——其向 tabBars.buttons
/// 的传播性未实测（Task 2 遗留）；本测试实证裁决：先以文本「歌曲」确认播种完成，
/// 再以短超时探测 A11yID 标识——中 → 全程 identifier；不中 → 回退中文文本
///（「歌曲」「专辑」「歌单」「文件夹」）。裁决 print 进测试日志
///（TAB_SELECTOR_ARBITRATION），feed Task 7/8。
///
/// 诚实断言（Review Focus #1：只断言用户可见结果）：fixtures 无元数据
///（make-fixtures.sh 纯合成正弦源）→ Indexer 经 FilenameHeuristic 回落库：
/// title = 文件名 stem、artist/album = nil。各 tab 实况：
/// - 歌曲：4 个 fixture stem 出现（sample_a/sample_b/sample_c/中文 测试 曲目）；
/// - 专辑：album nil → AlbumsView 归「未知专辑」单组 → 断言「未知专辑」+「4 首」；
/// - 歌单：seeder 不建用户歌单 →「我的歌单」section 不渲染；
///   智能歌单四项（最近添加/最近播放/未整理/我爱的）恒显（裁决 5 实时计算）；
/// - 文件夹：seed 经 ImportService 复制 TestFixtures 文件夹（保留结构，
///   relativePath = "TestFixtures/xxx"）→ 顶层文件夹组「TestFixtures」+「4 首」。
final class BrowseSearchJourneyTests: CrateUITests {

    /// tab 标识字符串——**镜像** `CrateApp/UI/AccessibilityIDs.swift` 的 `A11yID.tab*` 值。
    /// 不直接 import/引用常量：A11yID 是 CrateApp 模块 internal 符号，UI 测试 bundle
    /// 跨模块不可见（AccessibilityIDs.swift 文档注释钉死的契约——「UITests 以这些常量
    /// 对应的字符串值做选择器」）。值改动 = 破坏测试契约，两处须同改。
    private enum TabID {
        static let tracks = "tab.tracks"
        static let albums = "tab.albums"
        static let playlists = "tab.playlists"
        static let folders = "tab.folders"
    }

    /// fixture 显示名（= 文件名 stem；FilenameHeuristic 回退，fixtures 无标题元数据）。
    private static let fixtureNames = ["sample_a", "sample_b", "sample_c", "中文 测试 曲目"]

    /// TestFixtures 绝对路径：以测试文件位置锚定（UITests/ → 仓库根/TestFixtures），
    /// 与 SeedUITests 同法（Task 5 fixtures 约定；gitignored，需先跑 make-fixtures.sh）。
    private static var fixturesPath: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // 仓库根
            .appendingPathComponent("TestFixtures", isDirectory: true)
            .path
    }

    /// tab 选择器裁决缓存（nil = 未探测）。
    private var tabsUseIdentifier: Bool?

    override func setUp() async throws {
        try await super.setUp()
        // 与 SeedUITests 同 launch 模式：基类已无参 launch（生产路径 → onboarding）；
        // terminate 后带播种参数重启（-UITestSeed 绕过 iCloud 门禁 → .ready）。
        app.terminate()
        app.launchEnvironment["UITestSeed"] = Self.fixturesPath
        app.launch()
    }

    // MARK: - 旅程 1a：浏览四 tab

    /// seed 后逐一 tap 四个 tab，断言各 tab 出现 fixture 内容（按代码实况，见类注释）。
    func test_browseFourTabs_showSeededTracks() {
        // 等待播种完成：「歌曲」tab 按钮出现 = .ready（门禁绕过 + 索引完成）。
        // 30s 与 SeedUITests 一致（播种复制 + 首索引耗时不可控）。
        XCTAssertTrue(app.tabBars.buttons["歌曲"].waitForExistence(timeout: 30),
                      "「歌曲」tab 未出现（疑似播种未完成/门禁未绕过）。a11y 树：\n\(app.debugDescription)")

        probeTabSelector()

        // 1) 歌曲 tab：4 个 fixture stem（TrackRow 标题行）。
        tapTab(TabID.tracks, "歌曲")
        expectVisible(Self.fixtureNames, timeout: 15)

        // 2) 专辑 tab：fixtures 无 album 元数据 → 全部归「未知专辑」单组（4 首）。
        tapTab(TabID.albums, "专辑")
        expectVisible(["未知专辑", "4 首"], timeout: 10)

        // 3) 歌单 tab：seeder 不建用户歌单 →「我的歌单」section 不渲染；
        //    「智能歌单」section 四项恒显（SmartRule.allCases，实时计算不落库）。
        tapTab(TabID.playlists, "歌单")
        expectVisible(["智能歌单", "最近添加", "最近播放", "未整理", "我爱的"], timeout: 10)
        XCTAssertFalse(app.staticTexts["我的歌单"].exists,
                       "seeder 不建用户歌单，「我的歌单」section 不应渲染")

        // 4) 文件夹 tab：seed 复制 TestFixtures 文件夹（ImportService 保留结构）→
        //    relativePath 含 "/" → 顶层文件夹组「TestFixtures」（4 首）。
        tapTab(TabID.folders, "文件夹")
        expectVisible(["TestFixtures", "4 首"], timeout: 10)
    }

    // MARK: - 旅程 1b：搜索

    /// 歌曲 tab 搜索：输入 fixture 名片段 "sample" → 只剩 3 个匹配项，
    /// 「中文 测试 曲目」被滤除（标题/艺术家/路径均不含 "sample"）；
    /// 清空（逐字符删除键）→ 4 项恢复。
    func test_search_filtersTracks() {
        XCTAssertTrue(app.tabBars.buttons["歌曲"].waitForExistence(timeout: 30),
                      "「歌曲」tab 未出现（疑似播种未完成/门禁未绕过）。a11y 树：\n\(app.debugDescription)")

        probeTabSelector()
        tapTab(TabID.tracks, "歌曲") // 歌曲是默认首 tab，显式 tap 保证确定性。
        expectVisible(Self.fixtureNames, timeout: 15)

        // .searchable 系统搜索框（TracksListView，prompt「搜索标题、艺术家、路径」）。
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 10),
                      "搜索框未找到。a11y 树：\n\(app.debugDescription)")
        searchField.tap()
        searchField.typeText("sample")

        // 过滤结果：sample_a/b/c 保留；中文曲目滤除（负断言基于实际可见文本）。
        XCTAssertTrue(app.staticTexts["sample_a"].waitForExistence(timeout: 5),
                      "过滤后 sample_a 应保留")
        XCTAssertTrue(app.staticTexts["sample_b"].exists, "过滤后 sample_b 应保留")
        XCTAssertTrue(app.staticTexts["sample_c"].exists, "过滤后 sample_c 应保留")
        XCTAssertFalse(app.staticTexts["中文 测试 曲目"].exists,
                       "不匹配曲目应被搜索过滤")

        // 清空（"sample" = 6 字符 → 删除键 6 次）→ 全部恢复。
        for _ in 0..<"sample".count {
            app.keys["delete"].tap()
        }
        expectVisible(Self.fixtureNames, timeout: 5)
    }

    // MARK: - 选择器辅助

    /// tab 标识传播性实证（Task 2 遗留裁决）：以 TabID.tracks 查询 tabBars.buttons。
    /// 前置：「歌曲」文本 tab 已存在（调用方已等播种完成），存在性不受播种耗时干扰。
    /// 裁决 print 进日志，供报告与 Task 7/8 复用。
    private func probeTabSelector() {
        guard tabsUseIdentifier == nil else { return }
        let hit = app.tabBars.buttons[TabID.tracks].waitForExistence(timeout: 2)
        tabsUseIdentifier = hit
        print("TAB_SELECTOR_ARBITRATION: tabBars.buttons[\"\(TabID.tracks)\"] → "
            + "\(hit ? "HIT（identifier 传播到 tab bar 按钮）" : "MISS（回退中文文本）")")
    }

    /// tap tab：探测命中 identifier → 用标识；否则回退中文文本（计划钉死的选择器策略）。
    private func tapTab(_ id: String, _ text: String,
                        file: StaticString = #filePath, line: UInt = #line) {
        let element = tabsUseIdentifier == true ? app.tabBars.buttons[id] : app.tabBars.buttons[text]
        XCTAssertTrue(element.waitForExistence(timeout: 5),
                      "tab 元素不存在（\(tabsUseIdentifier == true ? "identifier" : "文本")：\(tabsUseIdentifier == true ? id : text)）。a11y 树：\n\(app.debugDescription)",
                      file: file, line: line)
        element.tap()
    }

    /// 断言一组文本出现在 a11y 树（用户可见结果）。
    private func expectVisible(_ texts: [String], timeout: TimeInterval = 10,
                               file: StaticString = #filePath, line: UInt = #line) {
        for text in texts {
            XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: timeout),
                          "未找到文本：\(text)", file: file, line: line)
        }
    }
}
