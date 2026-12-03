import CoreData

/// 队列状态持久化实体（T10，R5）：全库**单条记录**（id 固定 "queue"），
/// data = JSONEncoder 编码的 QueueState（同步范围 = current + upNext + repeat + shuffle，不含位置，spec 7.4）。
///
/// `@objc(QueueStateRecord)` 必需：与 Track/Playlist 同因——model 实体无 representedClassName，
/// 本 SDK（Xcode 26）的 Core Data 不再按实体名回退查类（默认 managedObjectClassName 为
/// "NSManagedObject"，typed fetch 下转型 crash）——托管类解析由
/// `PersistenceController.makeModel()` 在 model 上显式绑定 "QueueStateRecord"。
@objc(QueueStateRecord)
final class QueueStateRecord: NSManagedObject {
    /// 固定值 "queue"（单记录设计；CloudKit 同步键）。
    @NSManaged var id: String
    /// JSON 编码的 QueueState。
    @NSManaged var data: Data?
}
