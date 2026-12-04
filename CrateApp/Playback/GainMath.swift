import Foundation

/// ReplayGain 增益数学（T12，R1 签名钉死）。
///
/// 测量/策略分离：ReplayGainAnalyzer 只测量（返回实测 RMS dB），
/// 钳位/增益/乘子计算全部归这里（纯数学，可单测）。
enum GainMath {
    static let targetRMSDB: Float = -18     // 归一化目标 RMS
    static let maxGainDB: Float = 10        // 钳位 ±10 dB（防极静文件被放大到失真）

    /// gain = clamp(target - measured, -max, +max)。
    static func gain(forMeasuredRMSdB measured: Float) -> Float {
        min(max(targetRMSDB - measured, -maxGainDB), maxGainDB)
    }

    /// 线性乘子 = 10^(gain/20)：0 dB → 1.0，+6 dB → ≈2.0，-6 dB → ≈0.5。
    static func volumeMultiplier(gainDB: Float) -> Float {
        pow(10, gainDB / 20)
    }
}
