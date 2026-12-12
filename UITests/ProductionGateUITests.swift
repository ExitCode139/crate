import XCTest

/// Fix round C（coverage V1，2026-12-12 全分支终审）：seed 门禁的**生产（无 env）分支**
/// 此前零测试断言——本测试不带 UITestSeed 启动，断言播种 fixtures 在生产路径永不出现。
/// 机器无关：模拟器 iCloud 已登录（.ready 真实曲库）或未登录（.onboarding）均合法，
/// 两种相位下 make-fixtures.sh 生成的 fixture stems（sample_a/b/c、中文名）都不应可见。
/// 若 seedDir == nil 门禁被反转或曲库根分叉写错 → 本测试红。
final class ProductionGateUITests: CrateUITests {
    func test_noSeedEnv_seededFixturesInvisible() {
        XCTAssertTrue(app.waitForExistence(timeout: 10), "app 未启动")
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5), "主窗口不存在")

        // 等启动流程落定：iCloud 已登录 → .ready 四 tab；未登录 → 停留 onboarding。均合法。
        let tracksTab = app.tabBars.buttons["歌曲"]
        if tracksTab.waitForExistence(timeout: 20) {
            tracksTab.tap()
        }

        // 负断言：无论到达哪个相位，fixture stems 都不得出现。
        for name in ["sample_a", "sample_b", "sample_c", "中文 测试 曲目"] {
            XCTAssertFalse(app.staticTexts[name].exists,
                           "播种 fixture \(name) 出现在生产路径（无 env）——疑似 UITestSeed 门禁失效")
        }
    }
}
