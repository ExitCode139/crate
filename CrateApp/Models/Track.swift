import CoreData

/// Track 实体的 @NSManaged 子类（代码-only，无 model/migration 变更）。
///
/// `@objc(Track)` 必需：model 的 Track 实体没有 representedClassName，且本 SDK（Xcode 26）
/// 的 Core Data 不再按实体名回退查类（默认 managedObjectClassName 为 "NSManagedObject"，
/// 直接 fetch 只得到基类，`NSFetchRequest<Track>` 下转型 crash）——托管类解析由
/// `PersistenceController.makeModel()` 在 model 上显式绑定 "Track"，再经
/// `NSPersistentContainer(name:managedObjectModel:)` 交给容器（容器创建后 model 不可再改）。
/// 无 @objc 名时 Swift 类的运行时名是 "CrateApp.Track"，绑定同样解析不到。
/// T7/T8 的 typed 访问依赖此类。
@objc(Track)
final class Track: NSManagedObject {
    @NSManaged var addedAt: Date?
    @NSManaged var album: String?
    @NSManaged var artist: String?
    @NSManaged var coverArtData: Data?
    /// 数值属性全部用 NSNumber（本 SDK：Xcode 26 的 Core Data 已移除 usesScalarValueType——
    /// 所有数值属性的 ObjC 访问器都是对象型；标 Swift 标量如 Int64 会把 C 标量当对象指针传，
    /// Core Data 强制转换时 EXC_BAD_ACCESS，已用 macOS 探针复现+验证修复）。读取用 .int64Value / .doubleValue / .intValue。
    @NSManaged var duration: NSNumber?
    @NSManaged var fileSize: NSNumber
    @NSManaged var fileName: String
    @NSManaged var format: String
    @NSManaged var genre: String?
    @NSManaged var id: String?
    @NSManaged var lastPlayedAt: Date?
    @NSManaged var localState: String
    @NSManaged var lovedAt: Date?
    @NSManaged var playlistItems: NSSet?
    @NSManaged var relativePath: String
    @NSManaged var replayGainDB: NSNumber?   // ReplayGain dB（T12，R6；NSNumber——同 duration 的原因）
    @NSManaged var title: String?
    @NSManaged var year: NSNumber?   // 同 duration：可选标量用 NSNumber?
}
