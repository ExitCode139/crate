import XCTest
@testable import CrateApp

/// T16（R2 定稿）CarPlay 连接预取接线测试（FAIL→PASS）。
///
/// 注入面可行性自查（2026-12-05，SDK/可见性实证——R2 要求）：
/// 1. CPInterfaceController 无公开 init（SDK 实证：CarPlay.framework/Headers/CPInterfaceController.h
///    仅 @interface 声明、无任何 initWith）→ 单元测试无法构造实例驱动 didConnect；
/// 2. PrefetchService 为 `final class`（PrefetchService.swift L36）→ 无法子类化替身；
/// 3. prefetch 为 best-effort 零 surface（T13 R3）且真实 .onDemand/.downloading 需 iCloud 占位、
///    测试 FS 不可构造（PrefetchSelectionTests L64–65 先例注）→ 无可观测调用面。
/// → 按 R2 降级为轻量接线测试：① carConnect 常量锁 + ② didConnect 源码接线契约断言
///   （后者提供本任务接线改动的 FAIL→PASS 决定性证据）。upNext 有序语义已由
///   PlayerCoordinatorTests（state.upNext 断言）与 QueueOpsTests 覆盖，不重复。
final class CarPlaySceneDelegateTests: XCTestCase {

    /// R2 降级①：PrefetchLimits.carConnect = 5（spec 7.5 / plan L512 钉死值；R1 接线消费此常量）。
    func test_carConnectLimitPinned() {
        XCTAssertEqual(
            PrefetchLimits.carConnect, 5,
            "spec 7.5：车机连接预取数钉死 5（R1 接线 limit 值）"
        )
    }

    /// R2 降级②（接线契约，TDD FAIL→PASS）：didConnect 尾部（MainActor.assumeIsolated 内、
    /// 模板设置完成后）含 R1 钉死调用逐字——
    /// `prefetch(trackIDs: appModel.player.state.upNext, limit: PrefetchLimits.carConnect)`。
    /// 只预取不起播（spec 7.5 builder 决定）；upNext 空 → PrefetchService fetch miss 自然 no-op。
    func test_didConnectWiringSourceContract() throws {
        // #filePath = 本测试文件绝对路径 → 上溯两级 = 仓库根（Tests/ 的父目录）。
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceURL = repoRoot.appendingPathComponent(
            "CrateApp/CarPlay/CarPlaySceneDelegate.swift"
        )
        let text = try String(contentsOf: sourceURL, encoding: .utf8)
        // 归一化：去除全部空白后匹配钉死调用（对换行/缩进风格不敏感）。
        let normalized = text
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\n", with: "")
        XCTAssertTrue(
            normalized.contains(
                "prefetch(trackIDs:appModel.player.state.upNext,limit:PrefetchLimits.carConnect)"
            ),
            "R1 接线缺失：didConnect 尾部须含 " +
            "prefetch(trackIDs: appModel.player.state.upNext, limit: PrefetchLimits.carConnect)"
        )
    }
}