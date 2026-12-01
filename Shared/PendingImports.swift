import Foundation

/// App Group 导入队列交接协议（主 App ↔ Share Extension，跨进程只能走共享容器文件）。
///
/// 流程：Share Extension 收到共享音频 → `add(fileURL:)` 复制进 App Group 容器的
/// `PendingImports/`；主 App 每次 launch/foreground 调 `takeAll()` 把文件移走消费。
/// 绝不删除 pending 文件（只移走）——move 失败的文件留在原地，下次 foreground 重试（不静默丢）。
///
/// 消费后的 staging 文件由调用方（AppModel）管理：导入成功 → 删除；导入失败 → 保留并报错
/// （全局约束：不静默失败）。
enum PendingImports {

    /// App Group 标识（与两个 target 的 entitlements 一致；owner 首次签名前与 bundle id 一并替换）。
    private static let groupIdentifier = "group.com.example.crate"

    /// 测试缝：设为临时目录即可模拟 App Group 容器（测试须在 tearDown 复位 nil）。
    static var containerOverride: URL?

    /// App Group 容器下的 `PendingImports/` 目录（不存在则创建）。
    /// 注：容器 URL 取不到（无 entitlement/未签名）时 force-unwrap——该路径只在
    /// `phase != .onboarding`（已登录 iCloud，签名可用）后才会被调用。
    static func pendingDirectory() -> URL {
        let container = containerOverride
            ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)!
        let pending = container.appendingPathComponent("PendingImports", isDirectory: true)
        try? FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
        return pending
    }

    /// 把 `fileURL` 复制进 pending 目录（UUID 前缀命名，避免同名碰撞）。
    /// 复制而非移动：源文件可能属于别的 App（Files/其他来源），不动它。
    static func add(fileURL: URL) throws {
        let pending = pendingDirectory()
        let destination = pending.appendingPathComponent(UUID().uuidString + "-" + fileURL.lastPathComponent)
        try FileManager.default.copyItem(at: fileURL, to: destination)
    }

    /// 移走并清空 pending 目录：把每个文件 move 到 app-temp staging 目录，返回 staging URLs。
    /// 空队列 → []。个别文件 move 失败 → 留在 pending（下次重试），只返回成功移走的。
    static func takeAll() -> [URL] {
        let pending = pendingDirectory()
        let fileManager = FileManager.default

        guard let entries = try? fileManager.contentsOfDirectory(
            at: pending,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return []
        }
        // 队列无常规文件 → 直接 []，不创建 staging 目录（Fix round 1：旧实现先建目录再查队列，
        // 空队列的每次 foreground 都会在 app-temp 留下一个空目录）。
        let files = entries.filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        guard !files.isEmpty else { return [] }

        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("Crate-ImportStaging-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            // staging 都建不了 → 无消费能力；pending 原样保留（不丢文件）
            return []
        }

        var moved: [URL] = []
        for entry in files {
            let destination = staging.appendingPathComponent(entry.lastPathComponent)
            if (try? fileManager.moveItem(at: entry, to: destination)) != nil {
                moved.append(destination)
            }
        }
        return moved
    }
}
