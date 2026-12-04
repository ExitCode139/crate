import XCTest
@testable import CrateApp

/// GainMath 纯数学测试（T12，R8：plan 点名 4 例，FAIL→PASS）。
///
/// 覆盖：target(-18 dB) 归一化 + ±10 dB 钳位上下界 + 20 dB ≈ ×2 线性乘子。
/// 纯逻辑任务：无 FS/Core Data/UserDefaults，无 setUp/tearDown 资源，不标 @MainActor（T9 先例）。
final class GainMathTests: XCTestCase {

    /// measured=-9.0 → gain ≈ -9.0（±0.01）：target(-18) - measured(-9) = -9，未触钳位。
    func test_gainNormalizesToTarget() {
        XCTAssertEqual(GainMath.gain(forMeasuredRMSdB: -9.0), -9.0, accuracy: 0.01)
    }

    /// measured=-63 → target - measured = +45 → 钳到 +10（防极静文件被放大到失真）。
    func test_gainClampedAtPlusTen() {
        XCTAssertEqual(GainMath.gain(forMeasuredRMSdB: -63), 10)
    }

    /// measured=-5 → target - measured = -13 → 钳到 -10。
    func test_gainClampedAtMinusTen() {
        XCTAssertEqual(GainMath.gain(forMeasuredRMSdB: -5), -10)
    }

    /// gain=+6 → 10^(6/20) ≈ 2.0（±0.01）；gain=0 → 1.0。
    func test_volumeMultiplier() {
        XCTAssertEqual(GainMath.volumeMultiplier(gainDB: 6), 2.0, accuracy: 0.01)
        XCTAssertEqual(GainMath.volumeMultiplier(gainDB: 0), 1.0)
    }
}
