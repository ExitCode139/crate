import XCTest
import CoreData
@testable import CrateApp

@MainActor
final class PersistenceModelTests: XCTestCase {
    private var controller: PersistenceController!

    override func setUp() {
        super.setUp()
        controller = PersistenceController.makeTestingStack()
    }

    override func tearDown() {
        controller = nil
        super.tearDown()
    }

    /// 插入 Track(relativePath:"a/b.mp3", title:"T") → 按 relativePath fetch → 相等。
    func test_trackRoundTrip() throws {
        let context = controller.mainContext

        let track = insert(entityName: "Track", into: context)
        track.setValue(UUID().uuidString, forKey: "id")
        track.setValue("a/b.mp3", forKey: "relativePath")
        track.setValue("T", forKey: "title")
        try context.save()

        let request = NSFetchRequest<NSManagedObject>(entityName: "Track")
        request.predicate = NSPredicate(format: "relativePath == %@", "a/b.mp3")
        let fetched = try context.fetch(request)

        XCTAssertEqual(fetched.count, 1)
        guard let found = fetched.first else { return }
        XCTAssertEqual(found.value(forKey: "title") as? String, "T")
        XCTAssertEqual(found.value(forKey: "relativePath") as? String, "a/b.mp3")
    }

    /// Playlist + 3 个 PlaylistItem(orderIndex 0,1,2) → fetch 后按 orderIndex 排序取 track id == [t1,t2,t3]。
    func test_playlistOrderPreserved() throws {
        let context = controller.mainContext

        let t1 = makeTrack(id: "t1", in: context)
        let t2 = makeTrack(id: "t2", in: context)
        let t3 = makeTrack(id: "t3", in: context)

        let playlist = insert(entityName: "Playlist", into: context)
        playlist.setValue(UUID().uuidString, forKey: "id")
        playlist.setValue("P", forKey: "name")

        // 故意乱序插入，证明顺序来自 orderIndex 而非插入顺序。
        for (orderIndex, track) in [(2, t3), (0, t1), (1, t2)] {
            let item = insert(entityName: "PlaylistItem", into: context)
            item.setValue(UUID().uuidString, forKey: "id")
            item.setValue(orderIndex, forKey: "orderIndex")
            item.setValue(playlist, forKey: "playlist")
            item.setValue(track, forKey: "track")
        }
        try context.save()

        let request = NSFetchRequest<NSManagedObject>(entityName: "PlaylistItem")
        request.predicate = NSPredicate(format: "playlist == %@", playlist)
        request.sortDescriptors = [NSSortDescriptor(key: "orderIndex", ascending: true)]
        let items = try context.fetch(request)

        XCTAssertEqual(items.count, 3)
        let trackIds = items.compactMap { item in
            (item.value(forKey: "track") as? NSManagedObject)?.value(forKey: "id") as? String
        }
        XCTAssertEqual(trackIds, ["t1", "t2", "t3"])
    }

    // MARK: - Helpers

    private func insert(entityName: String, into context: NSManagedObjectContext) -> NSManagedObject {
        guard let entity = NSEntityDescription.entity(forEntityName: entityName, in: context) else {
            fatalError("Missing entity \(entityName)")
        }
        return NSManagedObject(entity: entity, insertInto: context)
    }

    private func makeTrack(id: String, in context: NSManagedObjectContext) -> NSManagedObject {
        let track = insert(entityName: "Track", into: context)
        track.setValue(id, forKey: "id")
        track.setValue("tracks/\(id).mp3", forKey: "relativePath")
        return track
    }
}
