import XCTest

/// 自动化测试系统 Task 1：UITests 基类 + 冒烟测试。
/// 后续旅程（Task 6–8）继承 `CrateUITests`（故基类不加 final）。
class CrateUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown() // iOS 26.2 SDK 坑：必须 try await super
    }
}

final class SmokeUITests: CrateUITests {
    /// 冒烟 = UI 测试管线不变量（controller 裁决 2026-12-11，选项 C 修正版）：
    /// app 能 build→install→launch→主窗口存在→a11y 树可查询。
    /// 状态无关：不断言 OnboardingView 文案，不断言四 tab。
    /// 四 tab 断言将在 Task 3 播种器（-UITestSeed，绕过 iCloud 门禁）落地后于 Task 6
    /// 恢复（计划 `test_browseFourTabs_showSeededTracks` 覆盖）。
    func test_appLaunches_a11yQueryable() {
        XCTAssertTrue(app.waitForExistence(timeout: 10))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5), "主窗口不存在")
        let tree = app.debugDescription
        XCTAssertFalse(tree.isEmpty, "a11y 树为空")
        XCTAssertTrue(tree.contains("Application"), "a11y 树缺少 Application 根节点")
    }
}

/// 可测性钩子 B（自动化测试系统 Task 3）：`-UITestSeed` 播种验证。
/// launch 带 `UITestSeed=<TestFixtures 绝对路径>` 环境 → app 绕过 iCloud 门禁
/// （本地曲库根）→ 复制白名单音频并索引 →「歌曲」tab 出现 fixture 曲目。
/// 无参冒烟（SmokeUITests）不受影响：播种分支仅在环境变量存在时生效。
final class SeedUITests: CrateUITests {

    /// TestFixtures 绝对路径：以测试文件位置锚定（UITests/ → 仓库根/TestFixtures），
    /// 任意 cwd 下调用一致（Task 5 fixtures 约定；gitignored，需先跑 make-fixtures.sh）。
    private static var fixturesPath: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // 仓库根
            .appendingPathComponent("TestFixtures", isDirectory: true)
            .path
    }

    override func setUp() async throws {
        try await super.setUp()
        // 基类已无参 launch（生产路径 → onboarding）；terminate 后带播种参数重启。
        app.terminate()
        app.launchEnvironment["UITestSeed"] = Self.fixturesPath
        app.launch()
    }

    /// 播种 → 门禁绕过 → fixture 曲目进曲库：
    /// 1. 四 tab 存在（仅 .ready 相位）= iCloud 门禁已绕过的证据；
    /// 2. 四个 fixture 显示名出现（fixtures 无标题元数据 → FilenameHeuristic 回退
    ///    → 显示名 = 文件名 stem）；
    /// 3. rejection.ape（白名单外，LibraryStore.audioExtensions 不含 ape）被拒——不出现；
    /// 4. 中文 + 空格文件名正常出现（含在 2 中）。
    func test_seedMakesTracksAppear() {
        // 「歌曲」tab bar 按钮存在 = .ready（RootView）= 门禁绕过成功。
        let tracksTab = app.tabBars.buttons["歌曲"]
        XCTAssertTrue(tracksTab.waitForExistence(timeout: 30),
                      "「歌曲」tab 未出现（疑似 iCloud 门禁未绕过）。a11y 树：\n\(app.debugDescription)")
        tracksTab.tap()

        for name in ["sample_a", "sample_b", "sample_c", "中文 测试 曲目"] {
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 30),
                          "未找到播种曲目：\(name)")
        }

        XCTAssertFalse(app.staticTexts["rejection"].exists, "rejection.ape 不应被播种（白名单外）")
    }
}
