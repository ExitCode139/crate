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
        let container = NSPersistentCloudKitContainer(name: "Crate")
        container.loadPersistentStores(completionHandler: { _, error in
            if let error = error as NSError? {
                fatalError("Unresolved Core Data error \(error), \(error.userInfo)")
            }
        })
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.automaticallyMergesChangesFromParent = true
        return PersistenceController(container: container)
    }

    /// 测试栈：in-memory store，model 解析路径与生产一致（NSPersistentContainer(name:)）。
    static func makeTestingStack() -> PersistenceController {
        let container = NSPersistentContainer(name: "Crate")
        guard let description = container.persistentStoreDescriptions.first else {
            fatalError("No persistent store descriptions for Crate model")
        }
        description.url = URL(fileURLWithPath: "/dev/null")
        description.type = NSInMemoryStoreType
        do {
            try container.loadPersistentStores { _, error in
                if let error {
                    fatalError("Failed to load in-memory store: \(error)")
                }
            }
        } catch {
            fatalError("Failed to load persistent stores: \(error)")
        }
        return PersistenceController(container: container)
    }
}
