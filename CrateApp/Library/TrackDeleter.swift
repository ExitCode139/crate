import Foundation
import CoreData

/// Track 删除执行器（T7 裁决 3）：可测单元，不埋在 SwiftUI view 里。
///
/// 语义 = 用户确认后：
/// 1) 本地文件存在 → 进废纸篓（**spec A4：绝不允许 removeItem**——废纸篓可恢复，绝不静默删除）；
/// 2) 随后删 Core Data 记录（Track.playlistItems = Cascade，R8b 已配置 → 相关 PlaylistItem 级联消失）。
///
/// 边界：localState == missing 或本地文件不存在（含曲库根未解析）→ 只删记录，绝不 crash。
/// 文件删除失败 → 抛错且记录保留（无"文件还在、记录已删"的中间状态，不静默失败）。
enum TrackDeleter {

    /// 删除失败（文件未成功进废纸篓等）。UI 展示后记录仍保留。
    struct DeletionError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// 真实废纸篓（生产路径）：`FileManager.trashItem`。
    /// 裁决 3 钉死的 `URL.startDeletingItem()` 在本 iOS SDK 不存在（macOS-only，已用
    /// swiftc -sdk iphonesimulator 探针确认）；trashItem 是 iOS 上同语义的废纸篓 API
    ///（可恢复、非静默删除），绝不用 removeItem。
    static func trash(_ url: URL) throws {
        var trashURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashURL)
    }

    /// 删除 `track`：`fileURL` 指向的文件存在 → 先进废纸篓，随后删记录并 save。
    /// `fileURL` 为 nil 或文件不存在 → 只删记录（missing 路径）。
    ///
    /// `trash` 可注入（测试缝）：模拟器的卷没有废纸篓，真实 trashItem 必失败
    ///（"volume doesn't have one"，实测确认）——测试注入确定性的移走操作，
    /// 断言"文件离开原路径 + 记录删 + 级联"（裁决 3 的测试意图）；
    /// 生产调用不带参数，恒走真实 trashItem（绝不允许 removeItem）。
    @MainActor
    static func delete(
        track: Track,
        fileURL: URL?,
        context: NSManagedObjectContext,
        trash: @MainActor (URL) throws -> Void = TrackDeleter.trash
    ) throws {
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                try trash(fileURL)
            } catch {
                // 文件没离开原位 → 不删记录（避免"文件还在、记录已删"；该记录下次索引也不会被误标 missing）。
                throw DeletionError(message: "移入废纸篓失败：\(error.localizedDescription)")
            }
        }
        // 删记录：Track.playlistItems 是 Cascade 关系（R8b），相关 PlaylistItem 随之消失。
        context.delete(track)
        try context.save()
    }
}
