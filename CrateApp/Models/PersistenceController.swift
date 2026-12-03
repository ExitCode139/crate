import CoreData

/// Core Data 持久化栈。生产环境使用 NSPersistentCloudKitContainer（iCloud.com.example.crate，私有数据库）；
/// 单元测试使用同一 model 的 in-memory 变体。
@MainActor
final class PersistenceController {
    /// 生产单例：磁盘存储 + CloudKit 同步。
    static let shared = PersistenceController.makeCloudKitStack()

    let container: NSPersistentContainer

    var mainContext: NSManagedObjectContext { container.viewContext }

    private init(container: NSPersistentContainer) {
        self.container = container
    }

    /// 生产栈：NSPersistentCloudKitContainer，容器标识来自 entitlements。
    static func makeCloudKitStack() -> PersistenceController {
        let container = NSPersistentCloudKitContainer(name: "Crate", managedObjectModel: makeModel())
        container.loadPersistentStores(completionHandler: { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved Core Data error \(error), \(error.userInfo)")
            }
        })
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.automaticallyMergesChangesFromParent = true
        return PersistenceController(container: container)
    }

    /// 测试栈：in-memory store，model 解析路径与生产一致（Bundle.main 的 Crate.momd + makeModel 绑定）。
    static func makeTestingStack() -> PersistenceController {
        let container = NSPersistentContainer(name: "Crate", managedObjectModel: makeModel())
        guard let description = container.persistentStoreDescriptions.first else {
            fatalError("No persistent store descriptions for Crate model")
        }
        description.url = URL(fileURLWithPath: "/dev/null")
        description.type = NSInMemoryStoreType
        container.loadPersistentStores { _, error in
            if let error {
                fatalError("Failed to load in-memory store: \(error)")
            }
        }
        return PersistenceController(container: container)
    }

    /// 构造 model 并做实体→子类绑定。两个行为变化决定了必须走
    /// `NSPersistentContainer(name:managedObjectModel:)`（本 SDK：Xcode 26 / iOS 26）：
    ///
    /// 1. 没有 representedClassName 的实体，managedObjectClassName 默认是 "NSManagedObject"
    ///    （旧版 Core Data 会按实体名回退查类；新版不会）——不显式绑定则 fetch 只产出基类
    ///    对象，`NSFetchRequest<Track>` 的 `[Track]` 下转型直接 crash。
    /// 2. 容器创建后其 model 不可再改：`setManagedObjectClassName:` 会抛
    ///    `_throwIfNotEditable` NSException，且 `managedObjectModel` 现在是只读属性——
    ///    所以只能先构造好 model 再交给容器，而不是建完容器再改。
    ///
    /// model 本身冻结（不得加 representedClassName），绑定在代码侧做。
    /// 已用 macOS 探针全链路验证：绑定后 coordinator 持有同一 model，
    /// fetch 元素类为 Track，NSNumber 属性存取正常。
    private static func makeModel() -> NSManagedObjectModel {
        guard let url = Bundle.main.url(forResource: "Crate", withExtension: "momd"),
              let model = NSManagedObjectModel(contentsOf: url) else {
            fatalError("Crate.momd not found in main bundle")
        }
        // T10：四实体全部绑定——T5 只绑 Track；漏绑实体的 managedObjectClassName 默认
        // "NSManagedObject"，typed fetch（NSFetchRequest<Playlist/PlaylistItem/QueueStateRecord>）下转型直接 crash
        //（与 T5 Crash-A 同根因）。Swift 类名均 @objc(与实体同名)，绑定值 = 实体名。
        for entity in model.entities {
            guard let name = entity.name else { continue }
            switch name {
            case "Track":
                entity.managedObjectClassName = "Track"
            case "Playlist":
                entity.managedObjectClassName = "Playlist"
            case "PlaylistItem":
                entity.managedObjectClassName = "PlaylistItem"
            case "QueueStateRecord":
                entity.managedObjectClassName = "QueueStateRecord"
            default:
                break
            }
        }
        return model
    }
}
