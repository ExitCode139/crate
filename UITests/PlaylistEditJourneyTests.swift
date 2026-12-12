import XCTest

/// 自动化测试系统 Task 8：旅程 3 — 歌单 + 元数据编辑。
///
/// 播种 = SeedUITests 同款（terminate → 带 `-UITestSeed` 重启）。
///
/// 实况裁决（代码阅读 + Task 6/7 probe 实证 + 本任务 fix round，详见 task-8-report.md）：
/// - **无独立歌单创建 UI**：PlaylistsView 只渲染列表（seeder 不建用户歌单 →「我的歌单」
///   section 播种后不渲染，Task 6 实证）；创建内嵌在 AddToPlaylistSheet 的「新建歌单并加入」
///   区（TextField「歌单名称」+「创建」按钮；TextField.onSubmit 同走 createPlaylist）
///   → 旅程走「曲目长按菜单 → 加入歌单 → 新建并加入」真实路径（创建与加入同一动作）。
/// - **菜单项选择器**：「加入歌单」/「信息」在 TrackRow 未挂 A11yID（仅 播放/爱 有
///   identifier）→ 文本选择器是唯一路径；Task 7 已实证 identifier 传播到 context menu
///   Button（`.love` 直接命中），未来给这两项补 identifier 即可直接消费（report 披露）。
/// - **元数据编辑入口 = 菜单「信息」**（简报设想「编辑」不符实况）→ TrackInfoSheet
///   （navigationTitle「歌曲信息」）；标题字段**每次修改即 save**（stringBinding set →
///   context.save()），「完成」仅关闭 sheet（toolbar 右上，不被键盘遮挡）。
/// - **行标识结构**（fix round 2 实证）：行内所有子元素共享行 identifier（封面 Image
///   「Song」/标题/艺术家/时长各一元素）→ 行操作按 identifier 分组；行计数 = 分组数。
/// - **跨运行状态污染 → 测试与显示名解耦**（fix round 3 重构）：播种不清库（upsert 幂等；
///   Core Data store 持久）→ 标题/歌单跨运行残留，fixtures stem 显示名**不再可靠**
///   （改题持久化——sqlite 实证）。设计改为：seedReady 等 4 个行分组（不断言 stem）；
///   交互目标 = **最顶行**（addedAt 降序排列跨运行稳定）；断言用运行时捕获的标题。
///   歌单名每运行唯一（时间戳）。
final class PlaylistEditJourneyTests: CrateUITests {

    // MARK: - 播种启动（SeedUITests 同款）

    /// TestFixtures 绝对路径：以测试文件位置锚定（UITests/ → 仓库根/TestFixtures）。
    private static var fixturesPath: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UITests/
            .deletingLastPathComponent() // 仓库根
            .appendingPathComponent("TestFixtures", isDirectory: true)
            .path
    }

    override func setUp() async throws {
        try await super.setUp()
        // 基类已无参 launch（生产路径 → onboarding）；terminate 后带播种参数重启。
        app.terminate()
        app.launchEnvironment["UITestSeed"] = Self.fixturesPath
        app.launch()
    }

    // MARK: - 通用交互 helpers（镜像 Task 7；文本优先，禁止坐标点击）

    /// 全树按 label 精确查找（跨元素类型；菜单项/按钮/文本通用）。
    private func findByLabel(_ label: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let query = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
        let el = query.firstMatch
        return el.waitForExistence(timeout: timeout) ? el : nil
    }

    /// 失败诊断：把当前 a11y 树写入临时目录（文本，非截图），返回路径供失败消息引用。
    private func dumpTreeOnFailure(_ stage: String) -> String {
        let dir = URL(fileURLWithPath: "/private/var/folders/kb/304n5tf116vghwzjzsy2tdqw0000gn/T/opencode/crate-task8-probe",
            isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("failure-\(stage).txt")
        try? app.debugDescription.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    /// 等待并点按 label 匹配元素。
    @discardableResult
    private func tapLabel(_ label: String, timeout: TimeInterval = 10,
                          file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        guard let el = findByLabel(label, timeout: timeout) else {
            let path = dumpTreeOnFailure("tapLabel-\(label)")
            XCTFail("未找到可点元素：\(label)（a11y 树转储：\(path)）", file: file, line: line)
            return app.firstMatch
        }
        el.tap()
        return el
    }

    /// 等待 label 消失（sheet/对话框关闭见证）。
    private func waitForLabelGone(_ label: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if findByLabel(label, timeout: 0.3) == nil { return true }
        }
        return false
    }

    /// 3 段式 track.row 行标识的可点元素集合（排除菜单项后缀段；隐藏 tab 残留行非
    /// hittable 自然排除——Task 7 probe 实证）。行内所有子元素共享行 identifier。
    private func hittableTrackRowElements() -> [XCUIElement] {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'track.row.'"))
            .allElementsBoundByIndex
            .filter {
                $0.exists && $0.isHittable && $0.identifier.split(separator: ".").count == 3
            }
    }

    /// 行分组（identifier → 行内元素）。
    private func trackRowGroups() -> [String: [XCUIElement]] {
        Dictionary(grouping: hittableTrackRowElements(), by: \.identifier)
    }

    /// 等待播种就绪：「歌曲」tab（.ready 证据）→ 点入 → 4 个行分组（fixtures 白名单
    /// 恒定 4 首；不断言具体 stem——标题跨运行可能已被改，见类注释）。
    private func seedReady(file: StaticString = #filePath, line: UInt = #line) {
        let tracksTab = app.tabBars.buttons["歌曲"]
        XCTAssertTrue(tracksTab.waitForExistence(timeout: 30),
                      "「歌曲」tab 未出现（疑似 iCloud 门禁未绕过）", file: file, line: line)
        tracksTab.tap()
        let deadline = Date().addingTimeInterval(30)
        var groups: [String: [XCUIElement]] = [:]
        while Date() < deadline && groups.count < 4 {
            groups = trackRowGroups()
            if groups.count < 4 { Thread.sleep(forTimeInterval: 0.25) }
        }
        XCTAssertEqual(groups.count, 4, "播种曲目应为 4 首（实际 \(groups.count) 组）",
                       file: file, line: line)
    }

    /// 组内标题元素：排除封面（SF Symbol music.note 默认 a11y 描述「Song」，probe 实证）/
    /// 艺术家（fixtures 无元数据 → 恒「未知艺术家」）/ 时长（m:ss 模式）后剩余者。
    private func titleElement(of group: [XCUIElement]) -> XCUIElement? {
        group.first { el in
            el.label != "Song" && el.label != "未知艺术家"
                && el.label.range(of: #"^\d+:\d{2}$"#, options: .regularExpression) == nil
        }
    }

    /// 最顶行标题元素（列表按 addedAt 降序——跨运行稳定；标题可能已被上轮改，
    /// 故不假设 stem）。交互目标选择器（两个旅程共用）。
    private func topRowTitleElement(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let groups = trackRowGroups()
            if !groups.isEmpty {
                // 最顶元素（frame.minY 最小）→ 其 identifier → 该行全部元素 → 标题元素。
                let allRows = hittableTrackRowElements()
                if let topEl = allRows.min(by: { $0.frame.minY < $1.frame.minY }),
                   let titleEl = titleElement(of: groups[topEl.identifier] ?? []) {
                    return titleEl
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        let path = dumpTreeOnFailure("top-row-not-found")
        XCTFail("未找到最顶行标题元素（树转储：\(path)）", file: file, line: line)
        return nil
    }

    /// 长按行 → contextMenu 打开。
    private func pressRow(_ row: XCUIElement) {
        row.press(forDuration: 1.0)
        // 菜单打开见证 = 后续 tapLabel 等待菜单项（未触发 → 失败带树转储现场）。
    }

    /// sheet TextField 定位：label 优先（SwiftUI TextField placeholder 即 a11y label，
    /// 两轮 probe 实证命中）；不中回退 firstMatch（sheet 内文本字段数量/顺序确定：
    /// AddToPlaylistSheet 仅「歌单名称」一个；TrackInfoSheet「信息」section 按
    /// 标题/艺术家/专辑/年份/流派顺序 → firstMatch = 标题）。生效路径 print 进日志。
    private func findTextField(_ label: String) -> XCUIElement? {
        let byLabel = app.textFields[label]
        if byLabel.waitForExistence(timeout: 3) {
            print("TEXT_FIELD_SELECTOR[\(label)]: label 命中 ✓")
            return byLabel
        }
        let first = app.textFields.firstMatch
        if first.waitForExistence(timeout: 2) {
            print("TEXT_FIELD_SELECTOR[\(label)]: label MISS → firstMatch 回退")
            return first
        }
        return nil
    }

    /// 等待元素变为可点（键盘遮挡场景下滚动 sheet 列表露出，最多 3 次）。
    private func waitUntilHittable(_ element: XCUIElement, attempts: Int = 3) {
        var tries = 0
        while !element.isHittable && tries < attempts {
            let sheet = app.sheets.firstMatch
            let target = sheet.exists ? sheet : app.tables.firstMatch
            if target.exists { target.swipeUp() }
            tries += 1
            Thread.sleep(forTimeInterval: 0.4) // 滚动手势动画落定（非 UI 状态等待）。
        }
    }

    // MARK: - 旅程测试（简报 Step 1，2 用例）

    /// 用例 1：新建歌单并加入 — 最顶行长按菜单「加入歌单」→ sheet「新建歌单并加入」
    /// 输入名称 +「创建」→「歌单」tab「我的歌单」section 出现新playlist → 进入详情
    /// 该曲目在列且恰 1 首。
    ///
    /// 创建与加入是同一真实 UI 路径（AddToPlaylistSheet.createPlaylist(named:with:)
    /// 同时传入 track）——app 无独立创建入口（PlaylistsView 无新建按钮，report 披露）。
    /// 目标曲目 = 最顶行（跨运行稳定）；成员断言用运行时捕获的标题（不假设 stem）。
    func test_createPlaylist_addTrack() {
        seedReady()

        guard let titleEl = topRowTitleElement() else { return }
        let trackTitle = titleEl.label
        print("PROBE-T8 歌单旅程目标曲目（最顶行）：\(trackTitle)")
        let playlistName = "测试歌单 \(Int(Date().timeIntervalSince1970))"

        // 1) 长按最顶行 → 菜单「加入歌单」→ AddToPlaylistSheet（文本选择器：
        //    该项无 A11yID；Task 7 裁决 identifier 传播性对未挂标识项不适用）。
        pressRow(titleEl)
        tapLabel("加入歌单")
        XCTAssertTrue(findByLabel("新建歌单并加入", timeout: 10) != nil,
                      "加入歌单 sheet 未打开。a11y 树：\(app.debugDescription)")

        // 2) 输入歌单名称 →「创建」（按钮被键盘遮挡时回退 Return = TextField.onSubmit）。
        guard let nameField = findTextField("歌单名称") else {
            let path = dumpTreeOnFailure("playlist-name-field-not-found")
            XCTFail("歌单名称输入框未找到（树转储：\(path)）")
            return
        }
        waitUntilHittable(nameField)
        XCTAssertTrue(nameField.isHittable, "歌单名称输入框不可点（滚动后仍被遮挡）")
        nameField.tap()
        nameField.typeText(playlistName)
        let createButton = app.buttons["创建"]
        if createButton.waitForExistence(timeout: 3), createButton.isHittable {
            createButton.tap()
        } else {
            app.keys["Return"].tap() // onSubmit → createPlaylist
        }

        // sheet 关闭 = 创建动作完成（「新建歌单并加入」section 消失）。
        XCTAssertTrue(waitForLabelGone("新建歌单并加入", timeout: 5),
                      "创建歌单后 sheet 未关闭（创建/onSubmit 未生效）")

        // 3)「歌单」tab →「我的歌单」section 出现 + 新playlist 行
        //    （Task 6 实证：播种后该 section 不渲染；创建后应出现）。
        app.tabBars.buttons["歌单"].tap()
        XCTAssertTrue(app.staticTexts["我的歌单"].waitForExistence(timeout: 10),
                      "创建歌单后「我的歌单」section 未出现")
        XCTAssertTrue(app.staticTexts[playlistName].waitForExistence(timeout: 5),
                      "playlist 列表未显示新playlist")

        // 4) 进入playlist 详情 → 恰 1 行且成员 = 目标曲目。
        guard let playlistRow = findByLabel(playlistName, timeout: 5) else {
            let path = dumpTreeOnFailure("playlist-row-not-found")
            XCTFail("playlist 行不可点（树转储：\(path)）")
            return
        }
        playlistRow.tap()
        let deadline = Date().addingTimeInterval(10)
        var groups: [String: [XCUIElement]] = [:]
        while Date() < deadline && groups.count != 1 {
            groups = trackRowGroups()
            if groups.count != 1 { Thread.sleep(forTimeInterval: 0.25) }
        }
        XCTAssertEqual(groups.count, 1,
                       "playlist 应恰含 1 首曲目（实际 \(groups.count) 组）")
        let memberLabels = groups.values.compactMap { titleElement(of: $0)?.label }
        XCTAssertEqual(memberLabels, [trackTitle],
                       "playlist 成员应为 \(trackTitle)（实际 \(memberLabels)）")
    }

    /// 用例 2：元数据编辑 — 最顶行长按菜单「信息」→ TrackInfoSheet 改标题 →「完成」关闭
    /// → 曲目列表显示新标题、旧显示名消失（displayTitle = title ?? fileName）。
    ///
    /// 标题字段每次修改即 save（stringBinding set → context.save()）；「完成」仅关闭。
    /// 先清空字段当前值（上轮遗留标题）再输入；唯一新标题每运行（时间戳）。
    /// 目标曲目 = 最顶行（跨运行稳定）；旧显示名 = 运行时捕获（不假设 stem）。
    func test_editMetadata_updatesTrackInfo() {
        seedReady()

        // 1) 最顶行 → 长按 → 菜单「信息」→ TrackInfoSheet（「歌曲信息」）。
        guard let titleEl = topRowTitleElement() else { return }
        let oldLabel = titleEl.label
        print("PROBE-T8 编辑旅程目标曲目（最顶行）：\(oldLabel) → 新标题")
        let newTitle = "元数据改题 \(Int(Date().timeIntervalSince1970))"
        pressRow(titleEl)
        tapLabel("信息")
        XCTAssertTrue(app.staticTexts["歌曲信息"].waitForExistence(timeout: 10),
                      "歌曲信息 sheet 未打开。a11y 树：\(app.debugDescription)")

        // 2) 标题字段：清空当前值（跨运行持久）→ 输入新标题。
        guard let titleField = findTextField("标题") else {
            let path = dumpTreeOnFailure("title-field-not-found")
            XCTFail("标题输入框未找到（树转储：\(path)）")
            return
        }
        titleField.tap()
        let currentValue = (titleField.value as? String) ?? ""
        for _ in currentValue {
            app.keys["delete"].tap()
        }
        titleField.typeText(newTitle)
        // 字段值 = 新标题（输入异步，轮询确认；固定 sleep 不可靠，Task 7 fix round 实证）。
        let valueDeadline = Date().addingTimeInterval(5)
        while Date() < valueDeadline && (titleField.value as? String) != newTitle {
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertEqual(titleField.value as? String, newTitle, "标题字段值与期望不符")

        // 3)「完成」关闭 sheet（toolbar 右上，不被键盘遮挡）。
        let doneButton = app.buttons["完成"]
        XCTAssertTrue(doneButton.waitForExistence(timeout: 5), "完成按钮未出现")
        doneButton.tap()
        XCTAssertTrue(waitForLabelGone("歌曲信息", timeout: 5), "歌曲信息 sheet 未关闭")

        // app 存活 sanity（tab bar 仍在 = 未崩溃；崩溃诊断与「列表未刷新」区分）。
        XCTAssertTrue(app.tabBars.buttons["歌曲"].waitForExistence(timeout: 5),
                      "sheet 关闭后 tab bar 消失（疑似 app 崩溃）")

        // 4) 曲目列表显示新标题、旧显示名消失；保存失败 alert 不出现（错误绝不静默）。
        if findByLabel(newTitle, timeout: 10) == nil {
            // 失败诊断 1：相关 label 枚举 + 全树转储（文本，非截图）。
            let relevant = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS '元数据' OR label CONTAINS 'sample' OR label CONTAINS '测试'"))
                .allElementsBoundByIndex
                .filter { $0.exists }
                .map { "\($0.elementType): \($0.label) [id=\($0.identifier)]" }
            print("DIAG-T8 相关 label（\(relevant.count)）：\n\(relevant.joined(separator: "\n"))")
            // 失败诊断 2：切 tab 往返后复查——表征「DidSave 刷新链未触发」vs
            //「ForEach 行标识稳定不重渲染」（controller 裁决依据）。
            app.tabBars.buttons["专辑"].tap()
            Thread.sleep(forTimeInterval: 1.5)
            app.tabBars.buttons["歌曲"].tap()
            let afterRoundTrip = findByLabel(newTitle, timeout: 5) != nil
            print("DIAG-T8 切 tab 往返后新标题出现：\(afterRoundTrip)")
            // 失败诊断 3：下拉刷新（.refreshable { browser.refresh() }——与 DidSave 同路径）
            // 能否修复：用户侧 workaround 表征。起点 dy=0.30 ≈ 首行上方（列表顶），
            // 元素相对归一化坐标拖拽（Task 7 sheet-dismiss 先例；非盲坐标点击）。
            let collectionView = app.collectionViews.firstMatch
            if collectionView.waitForExistence(timeout: 3) {
                let start = collectionView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
                let end = collectionView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                start.press(forDuration: 0.2, thenDragTo: end)
                Thread.sleep(forTimeInterval: 2.5) // 刷新动画 + refresh() 完成。
            }
            let afterPullRefresh = findByLabel(newTitle, timeout: 5) != nil
            print("DIAG-T8 下拉刷新后新标题出现：\(afterPullRefresh)")
            let path = dumpTreeOnFailure("new-title-not-in-list")
            XCTFail("曲目列表未显示新标题（树转储：\(path)）")
            return
        }
        let oldGoneDeadline = Date().addingTimeInterval(5)
        while Date() < oldGoneDeadline && app.staticTexts[oldLabel].exists {
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertFalse(app.staticTexts[oldLabel].exists,
                       "改标题后旧显示名「\(oldLabel)」应消失")
        XCTAssertFalse(app.staticTexts["保存失败"].exists,
                       "编辑不应触发保存失败 alert")
    }
}
