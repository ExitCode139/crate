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
