import CoreData

/// PlaylistItem 实体的 @NSManaged 子类（T7）。绑定说明同 Playlist（`PersistenceController.makeModel()`）。
@objc(PlaylistItem)
final class PlaylistItem: NSManagedObject {
    @NSManaged var id: String?
    /// 非可选 Integer 64：本 SDK（Xcode 26）访问器对象型，同 Track.fileSize——用 NSNumber，读 `.int64Value`。
    @NSManaged var orderIndex: NSNumber
    @NSManaged var playlist: Playlist?
    @NSManaged var track: Track?
}
