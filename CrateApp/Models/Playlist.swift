import CoreData

/// Playlist 实体的 @NSManaged 子类（T7；实体 T2 已入 model，但 T5 只绑定了 Track）。
///
/// 绑定（`entity.managedObjectClassName = "Playlist"`）在
/// `PersistenceController.makeModel()` 中做——漏绑则 typed fetch（`NSFetchRequest<Playlist>`）
/// 下转型 NSManagedObject 直接 crash（与 T5 Crash-A 同根因：Xcode 26 无按实体名回退）。
/// 本 SDK（Xcode 26）数值/Bool 属性的 ObjC 访问器是对象型 → NSNumber（同 Track.fileSize 教训），读 `.boolValue`。
@objc(Playlist)
final class Playlist: NSManagedObject {
    @NSManaged var createdAt: Date?
    @NSManaged var id: String?
    /// 非可选 Boolean：ObjC 世界以 NSNumber 存取（本 SDK 访问器对象型），读 `.boolValue`。
    @NSManaged var isSmart: NSNumber
    @NSManaged var items: NSSet?
    @NSManaged var name: String
    @NSManaged var smartRule: String?
}

extension Playlist {
    /// 列表行身份：实体 id（创建时设置），nil 时退回 name。
    var rowID: String { id ?? name }

    /// 本歌单的 tracks（按 orderIndex 升序；PlaylistItem.track 非空者）。
    func sortedTracks(in context: NSManagedObjectContext) -> [Track] {
        let request = NSFetchRequest<PlaylistItem>(entityName: "PlaylistItem")
        request.predicate = NSPredicate(format: "playlist == %@", self)
        request.sortDescriptors = [NSSortDescriptor(key: "orderIndex", ascending: true)]
        let items = (try? context.fetch(request)) ?? []
        return items.compactMap { $0.track }
    }
}
