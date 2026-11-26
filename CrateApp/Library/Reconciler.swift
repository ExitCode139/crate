import Foundation

/// 一次 reconcile 产生的操作。
enum ReconcileOp: Equatable {
    /// 扫描到、库中无记录 → 插入/更新（调用方按 relativePath upsert）。
    case upsert(ScannedFile)
    /// 库中有记录、扫描不到 → 标记缺失（relativePath；对已 missing 的记录重发是幂等的，由调用方应用）。
    case markMissing(String /*relativePath*/)
}

/// 纯逻辑：对比"库中已有 relativePath 集合"与"本次扫描结果"，产出操作列表。
enum Reconciler {
    /// - scanned 中有、existing 中无 → `.upsert`（按 scanned 顺序）；
    /// - existing 有、scanned 无 → `.markMissing`（按路径排序，输出确定）；
    /// - 两边都有 → 无 op。
    /// **reconcile 永不产生删除**——删除只来自用户显式确认（Task 7）。
    static func reconcile(existingPaths: Set<String>, scanned: [ScannedFile]) -> [ReconcileOp] {
        var ops: [ReconcileOp] = []

        for file in scanned where !existingPaths.contains(file.relativePath) {
            ops.append(.upsert(file))
        }

        let missing = existingPaths.subtracting(Set(scanned.map(\.relativePath)))
        for path in missing.sorted() {
            ops.append(.markMissing(path))
        }

        return ops
    }
}
