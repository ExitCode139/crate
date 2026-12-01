import Foundation

/// 轨道本地状态（**T7 定义，T8 消费**——计划 L324 的 T8 同名声明必须消费本定义，不得重复定义）。
/// raw value 精确为这四个（与 Track.localState 的存储字符串一一对应）。
///
/// 徽标标签（TrackRow）：在设备上 / 下载中 / 按需 / **缺失**。
/// missing 行：置灰但可点，点开显示"文件缺失"说明（TrackInfoSheet）。
/// 实时下载进度是 T8 的活——T7 只读 Track.localState 的存储值（经 `localStateValue` 计算属性）。
enum TrackLocalState: String {
    case onDevice
    case downloading
    case onDemand
    case missing

    /// 中文徽标（UI 展示用）。
    var badge: String {
        switch self {
        case .onDevice: return "在设备上"
        case .downloading: return "下载中"
        case .onDemand: return "按需"
        case .missing: return "缺失"
        }
    }
}

extension Track {
    /// 存储值（`localState`，String）↔ enum。
    /// 未知存储值（未来状态/脏数据）→ 回退 `.onDevice`（model 默认值），不 crash。
    var localStateValue: TrackLocalState {
        get { TrackLocalState(rawValue: localState) ?? .onDevice }
        set { localState = newValue.rawValue }
    }
}
