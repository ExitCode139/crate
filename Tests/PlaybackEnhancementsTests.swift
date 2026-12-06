import AVFoundation
import CarPlay
import CoreData
import XCTest
@testable import CrateApp

/// T17 三件套 TDD（brief R1：只对可测部分测试）。
/// 不可单测部分（观察者真实触发 / RCC 按钮 / CarPlay cell 渲染）归 build + launch 门禁
/// + docs/MANUAL_VERIFICATION.md 手动验证，此处不造假空洞测试。
/// - 条目 1：路由暂停判定纯函数（拔出 → true / 插回 → false / 正常 → false）；
///   中断 shouldResume 语义（began 记录 / ended 消费 / 手动暂停不触发续播）；
/// - 条目 2：lovedAt toggle（nil→Date、非nil→nil）+ 持久化；
/// - 条目 3：assistantCellConfiguration 断言（config 字段 + root 模板两 tab 非 nil，非空洞）。
///
/// 测试栈：PlayerCoordinatorTests 先例（in-memory 栈 + FakeEngine + 临时曲库根）；
/// coordinator @MainActor → 测试类标 @MainActor（仓库先例）。
@MainActor
final class PlaybackEnhancementsTests: XCTestCase {

    private var controller: PersistenceController!
    private var store: LibraryStore!
    private var tempDir: URL!
    private var engine: FakeEngine!
    private var coordinator: PlayerCoordinator!
    private var errors: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        controller = PersistenceController.makeTestingStack()
        store = LibraryStore()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybackEnhancementsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        store.libraryRootURL = tempDir
        engine = FakeEngine()
        coordinator = PlayerCoordinator(engine: engine, store: store, context: controller.mainContext)
        coordinator.onError = { [weak self] message in
            self?.errors.append(message)
        }
    }

    override func tearDown() async throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
            self.tempDir = nil
        }
        coordinator = nil
        engine = nil
        store = nil
        controller = nil
        errors = []
        try await super.tearDown()
    }

    // MARK: - 条目 1：路由变化暂停判定（纯函数）

    /// 拔出耳机（headphones → 扬声器）→ 应暂停（不从外放轰出）。
    func test_shouldPauseOnRouteChange_headphonesUnplugged() {
        XCTAssertTrue(AppModel.shouldPauseOnRouteChange(
            previousPorts: [.headphones],
            currentPorts: [.builtInSpeaker]
        ))
    }

    /// 拔出蓝牙（bluetoothA2DP → 扬声器）→ 应暂停。
    func test_shouldPauseOnRouteChange_bluetoothUnplugged() {
        XCTAssertTrue(AppModel.shouldPauseOnRouteChange(
            previousPorts: [.bluetoothA2DP],
            currentPorts: [.builtInSpeaker]
        ))
    }

    /// 非拔出情形不暂停：插回（扬声器→耳机）/ 全程扬声器 / 个人输出仍在 / 从无个人输出。
    func test_shouldPauseOnRouteChange_noPauseWhenNotUnplugged() {
        XCTAssertFalse(AppModel.shouldPauseOnRouteChange(
            previousPorts: [.builtInSpeaker], currentPorts: [.headphones]
        ))
        XCTAssertFalse(AppModel.shouldPauseOnRouteChange(
            previousPorts: [.builtInSpeaker], currentPorts: [.builtInSpeaker]
        ))
        XCTAssertFalse(AppModel.shouldPauseOnRouteChange(
            previousPorts: [.headphones], currentPorts: [.headphones, .builtInSpeaker]
        ))
        XCTAssertFalse(AppModel.shouldPauseOnRouteChange(
            previousPorts: [], currentPorts: [.builtInSpeaker]
        ))
    }

    // MARK: - 条目 1：中断 shouldResume 语义（纯函数序列）

    /// began（播放中）→ 记录续播意图；ended（意图 + 未播放）→ 续播；
    /// ended 已在播放（中断期间已恢复）→ 不双重续播；
    /// 用户中断前已自行暂停（began 未播放）→ 不记录意图 → ended 不续播（尊重 shouldResume）。
    func test_interruptionIntent_recordOnBeganConsumeOnEnded() {
        // began：播放中 → 暂停 + 记录意图。
        let intent = AppModel.interruptionBegan(isPlaying: true)
        XCTAssertTrue(intent)
        // ended：意图 + 未播放 → 自动续播。
        XCTAssertTrue(AppModel.interruptionEnded(shouldResume: intent, isPlaying: false))
        // ended：已在播放 → 不双重续播。
        XCTAssertFalse(AppModel.interruptionEnded(shouldResume: intent, isPlaying: true))
        // 用户自行暂停（began 未播放）→ 不记录意图 → ended 不续播。
        let noIntent = AppModel.interruptionBegan(isPlaying: false)
        XCTAssertFalse(noIntent)
        XCTAssertFalse(AppModel.interruptionEnded(shouldResume: noIntent, isPlaying: false))
    }

    // MARK: - 条目 2：lovedAt toggle + 持久化

    /// toggleLove：nil → Date（落库）；再 toggle → nil（落库）；save 成功 → errors 空。
    func test_toggleLove_nilToSetAndBackPersisted() {
        seedTrack(id: "t1")
        guard let track = coordinator.track(withID: "t1") else {
            return XCTFail("seedTrack 失败：track(withID:) 取不到 t1")
        }
        XCTAssertNil(track.lovedAt)

        coordinator.toggleLove(track: track)
        XCTAssertNotNil(track.lovedAt)
        // 持久化：同 context 再 fetch 仍见 lovedAt（save 已执行）。
        XCTAssertNotNil(coordinator.track(withID: "t1")?.lovedAt)

        coordinator.toggleLove(track: track)
        XCTAssertNil(track.lovedAt)
        XCTAssertNil(coordinator.track(withID: "t1")?.lovedAt)
        XCTAssertTrue(errors.isEmpty)
    }

    // MARK: - 条目 3：assistantCellConfiguration（非空洞：config 字段 + root 接线）

    /// config 字段：.top / .always / .playMedia（SDK init 签名实证，CPListTemplate.h L59）。
    func test_assistantCellConfiguration_fields() {
        let config = CPAssistantCellConfiguration(
            position: .top, visibility: .always, assistantAction: .playMedia
        )
        XCTAssertEqual(config.position, .top)
        XCTAssertEqual(config.visibility, .always)
        XCTAssertEqual(config.assistantAction, .playMedia)
    }

    /// root 模板（CPTabBarTemplate）两 tab 的 CPListTemplate 均接线 assistantCellConfiguration。
    func test_rootTemplates_haveAssistantCellConfiguration() {
        let template = CarPlayTemplates.root(coordinator: coordinator, context: controller.mainContext)
        let listTemplates = template.templates.compactMap { $0 as? CPListTemplate }
        XCTAssertEqual(listTemplates.count, 2)
        for listTemplate in listTemplates {
            XCTAssertNotNil(listTemplate.assistantCellConfiguration)
            XCTAssertEqual(listTemplate.assistantCellConfiguration?.position, .top)
            XCTAssertEqual(listTemplate.assistantCellConfiguration?.visibility, .always)
            XCTAssertEqual(listTemplate.assistantCellConfiguration?.assistantAction, .playMedia)
        }
    }

    // MARK: - Helpers

    /// seed Track（PlayerCoordinatorTests.seedTrack 同口径）。
    private func seedTrack(id: String) {
        let relativePath = "\(id).mp3"
        let track = Track(context: controller.mainContext)
        track.id = id
        track.title = id
        track.fileName = (relativePath as NSString).lastPathComponent
        track.format = (relativePath as NSString).pathExtension
        track.fileSize = NSNumber(value: 5)
        track.localState = "onDevice"
        track.relativePath = relativePath
        track.addedAt = Date()
        try? controller.mainContext.save()
    }
}