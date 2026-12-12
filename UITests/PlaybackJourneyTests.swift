import XCTest

/// 自动化测试系统 Task 7：旅程 2 — 播放 + 队列 + 爱。
///
/// 播种 = SeedUITests 同款（terminate → 带 `-UITestSeed` 重启）；显示名 = fixtures 文件名 stem。
///
/// 实况裁决（probe dump 实证，证据 = task-7-report.md + probe 转储）：
/// - **无 Up Next 队列 UI**：队列顺序的用户可见见证 = NowPlaying「下一首」按钮 +
///   sheet 标题序列。竞态消除：起播后轮询 sheet 播放按钮 label 见证 .stop（保留
///   current/upNext）再做队列操作——「播完吃掉已入队曲目」不可能发生。
/// - **爱状态见证** = 行菜单文案（爱 ↔ 取消爱，identifier 选择器实证可用）+
///   「我爱的」智能歌单成员。行内 heart.fill 图标与 sheet 心形**不进 a11y 树**
///   （装饰性；sheet 爱按钮 label 两态同为 "Love"）——图标本身不可断言，report 披露。
/// - **播放/暂停状态面** = nowPlaying.play 按钮 label 翻转（"Pause" ↔ "Play"，
///   SF Symbol a11y 描述实证），与 3s fixture 时长无关。
/// - **行定位** = 标题 staticText（track.id 随机 UUID 无法预计算；菜单项 identifier
///   经「行 identifier 发现」构造，实证传播到 context menu Button）。
final class PlaybackJourneyTests: CrateUITests {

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

    // MARK: - 通用交互 helpers（文本优先；identifier 实证路径兜底）

    /// 全树按 label 精确查找（跨元素类型；菜单项/按钮/文本通用）。
    private func findByLabel(_ label: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let query = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
        let el = query.firstMatch
        return el.waitForExistence(timeout: timeout) ? el : nil
    }

    /// 失败诊断：把当前 a11y 树写入临时目录（文本，非截图），返回路径供失败消息引用。
    private func dumpTreeOnFailure(_ stage: String) -> String {
        let dir = URL(fileURLWithPath: "/private/var/folders/kb/304n5tf116vghwzjzsy2tdqw0000gn/T/opencode/crate-task7-probe",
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

    /// 等待播种就绪：「歌曲」tab（.ready 证据）→ 点入 → 四 fixture 曲目行出现。
    private func seedReady(file: StaticString = #filePath, line: UInt = #line) {
        let tracksTab = app.tabBars.buttons["歌曲"]
        XCTAssertTrue(tracksTab.waitForExistence(timeout: 30),
                      "「歌曲」tab 未出现（疑似 iCloud 门禁未绕过）", file: file, line: line)
        tracksTab.tap()
        for name in ["sample_a", "sample_b", "sample_c", "中文 测试 曲目"] {
            XCTAssertTrue(rowExists(name, timeout: 30),
                          "未找到播种曲目：\(name)", file: file, line: line)
        }
    }

    /// 行长按 → contextMenu 打开（行标题元素落在行 contentShape 内）。
    private func openTrackMenu(_ trackName: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let row = listRowElement(for: trackName) else {
            let path = dumpTreeOnFailure("openTrackMenu-\(trackName)")
            XCTFail("未找到行元素：\(trackName)（树转储：\(path)）", file: file, line: line)
            return
        }
        row.press(forDuration: 1.0)
        // 菜单打开见证（任一首的菜单项出现即可；行 press 未触发菜单 → 后续 tapLabel 失败带现场）。
    }

    /// 列表行元素（行标题 staticText）：3 段式行 identifier + 曲目名 + **hittable**。
    /// 排除面（probe/fix round 实证）：mini bar 标题（无行 identifier）、隐藏 tab /
    /// 已关闭 sheet 的残留行（非 hittable）、菜单项（identifier 带 .play/.love 后缀）。
    private func listRowElement(for trackName: String) -> XCUIElement? {
        let candidates = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'track.row.' AND label == %@", trackName))
            .allElementsBoundByIndex
        return candidates.first(where: { $0.exists && $0.isHittable })
    }

    /// 行存在性（轮询 hittable 行元素）——替代 `app.staticTexts[name]` 裸下标：
    /// 起播后 mini bar 标题与行标题同 label，裸下标查询歧义（waitForExistence 实测失败）。
    private func rowExists(_ name: String, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if listRowElement(for: name) != nil { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    /// tap 曲目行（= 起播，TrackRow onTapGesture → playNow）。
    private func tapTrackRow(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let row = listRowElement(for: name) else {
            let path = dumpTreeOnFailure("tapTrackRow-\(name)")
            XCTFail("未找到可点行：\(name)（树转储：\(path)）", file: file, line: line)
            return
        }
        row.tap()
    }

    /// 行元素 identifier 发现：3 段式 `track.row.<uuid>`（排除 .play/.love 菜单项后缀）
    /// 且 label == 曲目名（行标题 staticText 携带行 identifier，probe 实证）。
    private func trackRowIdentifier(for trackName: String) -> String? {
        let candidates = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'track.row.'"))
            .allElementsBoundByIndex
        for el in candidates where el.exists {
            guard el.identifier.split(separator: ".").count == 3 else { continue }
            if el.label == trackName { return el.identifier }
        }
        return nil
    }

    /// 菜单内爱按钮：identifier 优先（A11yID.trackRowLove 契约字符串，经行发现构造），
    /// 不中回退菜单项文案（爱/取消爱）。生效路径 print 记录（report 裁决依据）。
    private func menuLoveButton(_ trackName: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement? {
        if let rowId = trackRowIdentifier(for: trackName) {
            let byId = app.buttons["\(rowId).love"] // = A11yID.trackRowLove(trackID:)
            if byId.waitForExistence(timeout: 3) {
                print("PROBE-T7 menu love selector: identifier (\(byId.identifier)) ✓")
                return byId
            }
        }
        let byText = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == '爱' OR label == '取消爱'"))
            .firstMatch
        if byText.waitForExistence(timeout: 5) {
            print("PROBE-T7 menu love selector: text fallback ✓")
            return byText
        }
        XCTFail("菜单中未找到爱/取消爱项（\(trackName)）", file: file, line: line)
        return nil
    }

    /// mini bar 区域（屏幕底部 0.62H–0.895H：mini bar 标题/艺人在此带内；列表行 < 0.61H、
    /// tab bar 标签 > 0.90H、sheet 标题 ~0.57H——均排除）。返回带内最低指定 label 元素。
    private func miniBarElement(withLabel label: String, timeout: TimeInterval = 10) -> XCUIElement? {
        let query = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label))
        let screenHeight = app.windows.firstMatch.frame.height
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let inZone = query.allElementsBoundByIndex.filter {
                $0.exists && $0.elementType == .staticText
                    && $0.frame.minY > screenHeight * 0.62
                    && $0.frame.minY < screenHeight * 0.895
            }
            if let best = inZone.max(by: { $0.frame.minY < $1.frame.minY }) {
                return best
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return nil
    }

    /// 打开 NowPlaying：点 mini bar（带内任意文本锚点，曲目名无关——消除
    /// 「上一曲播完 mini bar 已切歌」的重开竞态）→ 等「正在播放」。
    private func openNowPlaying(file: StaticString = #filePath, line: UInt = #line) {
        // mini bar 锚点 = 带内最低 staticText（标题或艺人都落在 mini bar contentShape 内）。
        let screenHeight = app.windows.firstMatch.frame.height
        let deadline = Date().addingTimeInterval(10)
        var anchor: XCUIElement?
        while Date() < deadline && anchor == nil {
            let candidates = app.staticTexts.allElementsBoundByIndex.filter {
                $0.exists && $0.frame.minY > screenHeight * 0.62
                    && $0.frame.minY < screenHeight * 0.895
            }
            anchor = candidates.max(by: { $0.frame.minY < $1.frame.minY })
            if anchor == nil { Thread.sleep(forTimeInterval: 0.25) }
        }
        guard let anchor else {
            let path = dumpTreeOnFailure("openNowPlaying-no-minibar")
            XCTFail("mini bar 未出现（无当前曲目？）（树转储：\(path)）", file: file, line: line)
            return
        }
        anchor.tap()
        XCTAssertTrue(findByLabel("正在播放", timeout: 10) != nil,
                      "NowPlaying sheet 未打开", file: file, line: line)
    }

    /// 等播放按钮 label 变化并返回新值（超时返回当前值 → 断言失败带现场）。
    /// 背景：isPlaying 非 @Published，NowPlayingView 靠 1s tick 重渲染刷新图标 label
    /// （fix round 1：固定 sleep 0.5s 实测可能早于 tick，读到旧值）。
    private func pollPlayButtonLabelChange(from oldLabel: String, timeout: TimeInterval = 5) -> String {
        let button = app.buttons["nowPlaying.play"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let current = button.label
            if current != oldLabel { return current }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return button.label
    }

    /// 轮询播放按钮 label 等于目标（停止态见证：`.stop` → isPlaying=false → "Play"）。
    /// 超时返回 false。背景同 pollPlayButtonLabelChange（1s tick 滞后，禁固定 sleep）。
    private func waitForPlayButtonLabel(_ target: String, timeout: TimeInterval = 8) -> Bool {
        let button = app.buttons["nowPlaying.play"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if button.exists && button.label == target { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return button.exists && button.label == target
    }

    /// sheet 标题断言：带 track 名的 staticText 且 frame 水平居中（sheet 标题居中于屏幕；
    /// 列表行/mini bar 标题左对齐——midX 区分，probe 实证：sheet 标题 midX ≈ 屏宽/2）。
    private func sheetTitleIs(_ name: String, timeout: TimeInterval = 10) -> Bool {
        let query = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", name))
        let screenWidth = app.windows.firstMatch.frame.width
        let screenHeight = app.windows.firstMatch.frame.height
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let centered = query.allElementsBoundByIndex.contains {
                $0.exists && $0.elementType == .staticText
                    && abs($0.frame.midX - screenWidth / 2) < 40
                    && $0.frame.minY > screenHeight * 0.35
            }
            if centered { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    /// 关闭 NowPlaying sheet：xmark 关闭按钮（identifier 实证 'xmark.circle.fill'；
    /// label "Close"）。identifier 路径已实证恒中；不中 = 显式失败并转储现场
    /// （review M3：删除从未触发的下滑手势兜底——兜底掩盖失败比显式失败更糟）。
    private func closeNowPlaying(file: StaticString = #filePath, line: UInt = #line) {
        let close = app.buttons["xmark.circle.fill"]
        guard close.waitForExistence(timeout: 3) else {
            let path = dumpTreeOnFailure("closeNowPlaying-no-xmark")
            XCTFail("NowPlaying 关闭按钮未出现（树转储：\(path)）", file: file, line: line)
            return
        }
        close.tap()
        // 「正在播放」消失 = sheet 关闭。
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if findByLabel("正在播放", timeout: 0.5) == nil { return }
        }
        let path = dumpTreeOnFailure("closeNowPlaying")
        XCTFail("NowPlaying sheet 未关闭（树转储：\(path)）", file: file, line: line)
    }

    // MARK: - 旅程测试（简报 Step 1，4 用例）

    /// 用例 1：tap 曲目行起播 → mini bar 出现该曲目 → 点 mini bar 开 NowPlaying 显示该曲目。
    ///
    /// 先播 sample_b 再播 sample_a：mini bar 标题 B→A 变化证明 tap 驱动起播
    /// （不受上次运行遗留 current 污染）。
    func test_tapTrack_startsPlayback_showsNowPlaying() {
        seedReady()

        // 起播 sample_b → mini bar 标题出现（底部带内）。
        tapTrackRow("sample_b")
        XCTAssertTrue(miniBarElement(withLabel: "sample_b") != nil,
                      "起播 sample_b 后 mini bar 未出现该曲目")

        // 起播 sample_a → mini bar 标题切换为 sample_a。
        tapTrackRow("sample_a")
        guard let miniBarA = miniBarElement(withLabel: "sample_a", timeout: 10) else {
            let path = dumpTreeOnFailure("tapTrack-mini-bar-not-switched")
            XCTFail("tap sample_a 后 mini bar 未切换到该曲目（树转储：\(path)）")
            return
        }

        // 点 mini bar → NowPlaying sheet 打开且标题 = 当前曲目。
        miniBarA.tap()
        XCTAssertTrue(findByLabel("正在播放", timeout: 10) != nil, "NowPlaying sheet 未打开")
        XCTAssertTrue(app.buttons["nowPlaying.play"].waitForExistence(timeout: 5),
                      "NowPlaying 播放按钮未出现")
        XCTAssertTrue(sheetTitleIs("sample_a"),
                      "NowPlaying 未显示当前曲目 sample_a（sheet 标题不符）")
    }

    /// 用例 2：队列语义 —「加入队列」= 尾追加、「下一首播放」= 插队首。
    /// 用户可见见证 = sheet 标题序列（Next 推进后的当前曲目）。
    ///
    /// 竞态消除（M1）：起播 A → 开 sheet → 轮询播放按钮 label == "Play"
    ///（`.stop` 的唯一可见见证——mini bar 标题不反映停止态）→ 关 sheet。
    /// 全部队列操作在停止态执行；且**先确认停止再入队**——播放中入队会在播完时
    /// 被 advance 吃掉已入队曲目，污染队列构造。起播失败亦不影响（label 立即 "Play"）。
    ///
    /// 语义钉住（I1，本轮 review）：enqueue(C) → enqueue(中文) → playNext(B)。
    /// 正确语义 upNext = [B, C, 中文] → Next 序列 B → C → 中文。可区分全部实现组合：
    /// - enqueue 误为插队首 → upNext = [B, 中文, C] → 第二个 Next 见证「中文」≠ sample_c → 败；
    /// - playNext 误为尾追加 → upNext = [C, 中文, B] → 第一个 Next 见证 C ≠ sample_b → 败；
    /// - 两者皆误 → upNext = [中文, C, B] → 第一个 Next 即败。
    /// （原单次 enqueue 版对 enqueue 尾追加 vs 插队首不可区分——两种实现 upNext 同为
    /// [B, C]——本用例以第二次入队钉住尾追加语义。）
    ///
    /// 残余时序注记：第二/三个 Next tap 须落在前一曲 3s 播放窗内（sheetTitleIs 轮询
    /// 标题出现即返回，实测 tap 间隔 ≪1s，裕度 >3×）。超窗 → 自动 advance 吃掉队首、
    /// 后续断言见证错曲——属时序性假失败而非语义错误（report 披露）。
    func test_queueSemantics_playNext() {
        seedReady()

        // 起播 A → 开 sheet 轮询停止态（label == "Play"）→ 关 sheet（M1）。
        // 先确认停止再入队：播放中入队会在播完时被 advance 吃掉。
        tapTrackRow("sample_a")
        openNowPlaying()
        XCTAssertTrue(waitForPlayButtonLabel("Play", timeout: 8),
                      "未在 8s 内见证停止态（播放按钮 label 未变 \"Play\"）")
        closeNowPlaying()

        // 「加入队列」C（尾追加）。
        openTrackMenu("sample_c")
        tapLabel("加入队列")

        // 第二次「加入队列」中文（I1：钉住尾追加语义——若 enqueue 误为插队首，
        // 此首将排在 C 之前，第二个 Next 见证即败）。
        openTrackMenu("中文 测试 曲目")
        tapLabel("加入队列")

        // 「下一首播放」B（插队首）。
        openTrackMenu("sample_b")
        tapLabel("下一首播放")

        // 打开 NowPlaying（current 仍为 A）→ Next 序列见证。
        openNowPlaying()
        XCTAssertTrue(sheetTitleIs("sample_a", timeout: 5), "入队后 current 应仍为 sample_a")
        let nextButton = app.buttons["nowPlaying.next"]
        XCTAssertTrue(nextButton.waitForExistence(timeout: 5), "next 按钮未出现")

        // 第一次 Next → 当前曲目 = sample_b（playNext 插队首生效）。
        nextButton.tap()
        XCTAssertTrue(sheetTitleIs("sample_b"),
                      "第一次 Next 后当前曲目 != sample_b（playNext 未插队首？）")

        // 第二次 Next → 当前曲目 = sample_c（enqueue 尾追加生效；
        // 若 enqueue 误为插队首，upNext=[B,中文,C]，此见证为「中文」→ 败）。
        nextButton.tap()
        XCTAssertTrue(sheetTitleIs("sample_c"),
                      "第二次 Next 后当前曲目 != sample_c（enqueue 尾追加错误？）")

        // 第三次 Next → 当前曲目 = 中文 测试 曲目（第二次入队生效、居尾位）。
        nextButton.tap()
        XCTAssertTrue(sheetTitleIs("中文 测试 曲目"),
                      "第三次 Next 后当前曲目 != 中文 测试 曲目（第二次入队未生效？）")

        closeNowPlaying()
    }

    /// 用例 3：爱 toggle — 菜单文案翻转（爱 ↔ 取消爱）+「我爱的」智能歌单成员见证
    /// + NowPlaying 爱按钮对当前曲目 loved 状态生效（sheet toggle → 菜单见证翻回）。
    ///
    /// 方向无关设计：先读菜单当前文案再翻转断言，不受遗留爱状态污染。
    /// 行内 heart.fill 图标不进 a11y 树（probe 实证）——图标翻转以菜单文案为可见等价面。
    func test_loveToggle_reflectsState() {
        seedReady()

        // 1) 行菜单 toggle：读 L0 → 点 → 重开菜单 → 文案必翻转。
        openTrackMenu("sample_b")
        guard let loveItem = menuLoveButton("sample_b") else { return }
        let l0 = loveItem.label
        loveItem.tap()

        openTrackMenu("sample_b")
        guard let loveItem2 = menuLoveButton("sample_b") else { return }
        let expected = l0 == "爱" ? "取消爱" : "爱"
        XCTAssertEqual(loveItem2.label, expected, "爱 toggle 后菜单文案未翻转")
        let nowLoved = loveItem2.label == "取消爱"

        // 2)「我爱的」智能歌单成员见证（实时计算，裁决 5）。
        // 菜单仍开：第一次 tab 点按被菜单 dismiss 吸收（probe 实证），第二次才切 tab。
        app.tabBars.buttons["歌曲"].tap() // 关菜单（吸收）
        app.tabBars.buttons["歌单"].tap() // 切歌单 tab
        tapLabel("我爱的")
        let inLovedPlaylist = rowExists("sample_b")
        XCTAssertEqual(inLovedPlaylist, nowLoved,
                       "「我爱的」歌单成员与爱状态不一致（loved=\(nowLoved)）")

        // 3) NowPlaying 爱按钮生效见证：规范化为 loved → 起播 → 打开 sheet →
        //    点 nowPlaying.love（loved→unloved）→ 关闭 → 菜单文案 = "爱"。
        app.tabBars.buttons["歌曲"].tap()
        XCTAssertTrue(rowExists("sample_b"))
        if !nowLoved {
            openTrackMenu("sample_b")
            if let item = menuLoveButton("sample_b"), item.label == "爱" {
                item.tap() // 补爱 → loved
            }
        }
        tapTrackRow("sample_b") // 起播 sample_b
        openNowPlaying()
        let loveButton = app.buttons["nowPlaying.love"]
        XCTAssertTrue(loveButton.waitForExistence(timeout: 5), "爱按钮未出现")
        loveButton.tap() // loved → unloved
        closeNowPlaying()

        app.tabBars.buttons["歌曲"].tap()
        XCTAssertTrue(rowExists("sample_b"))
        openTrackMenu("sample_b")
        guard let loveItem3 = menuLoveButton("sample_b") else { return }
        XCTAssertEqual(loveItem3.label, "爱",
                       "NowPlaying 爱 toggle 未反映到曲目爱状态（sheet toggle 未生效/未作用于当前曲目）")
    }

    /// 用例 4：NowPlaying 内播放/暂停 + 爱 toggle 生效（用户可见结果断言）。
    ///
    /// 播放/暂停见证：nowPlaying.play 按钮 label 翻转（"Pause" ↔ "Play"，SF Symbol
    /// a11y 描述，probe 实证）——与 3s fixture 时长无关（任意时间线两次 tap 均回到原 label）。
    /// 爱见证：起播前读 sample_c 菜单文案 L0（不点、不改状态）→ sheet 内点 nowPlaying.love →
    /// 关闭 → 菜单文案必为 !L0（sheet 爱按钮作用于当前曲目并持久化）。
    func test_playPause_loveFromNowPlaying() {
        seedReady()

        // 基线：读 sample_c 爱文案（不 toggle）→ 中性关闭菜单（点已选中的「歌曲」tab）。
        openTrackMenu("sample_c")
        guard let loveItem = menuLoveButton("sample_c") else { return }
        let l0 = loveItem.label
        app.tabBars.buttons["歌曲"].tap()

        // 起播 sample_c → 打开 sheet。
        tapTrackRow("sample_c")
        openNowPlaying()

        // --- 播放/暂停：label 翻转见证（两次 tap 对称回到原状态）。---
        // 状态面刷新 = NowPlayingView 1s tick 驱动（isPlaying 非 @Published，label 更新
        // 滞后 ≤1s）→ 轮询等变化，固定 sleep 不可靠（fix round 1 实证）。
        let playButton = app.buttons["nowPlaying.play"]
        XCTAssertTrue(playButton.waitForExistence(timeout: 5), "播放按钮未出现")
        let labelBefore = playButton.label
        playButton.tap()
        let labelAfter = pollPlayButtonLabelChange(from: labelBefore)
        XCTAssertNotEqual(labelAfter, labelBefore,
                          "播放/暂停切换后按钮状态面无变化（label: \(labelBefore) → \(labelAfter)）")
        app.buttons["nowPlaying.play"].tap()
        let labelRestored = pollPlayButtonLabelChange(from: labelAfter)
        XCTAssertEqual(labelRestored, labelBefore, "播放/暂停未切回原状态")

        // --- 爱 toggle 生效：sheet 点爱 → 关闭 → 菜单文案翻转见证。---
        let loveButton = app.buttons["nowPlaying.love"]
        XCTAssertTrue(loveButton.waitForExistence(timeout: 5), "爱按钮未出现")
        loveButton.tap()
        closeNowPlaying()

        app.tabBars.buttons["歌曲"].tap()
        XCTAssertTrue(rowExists("sample_c"))
        openTrackMenu("sample_c")
        guard let loveItem2 = menuLoveButton("sample_c") else { return }
        let expected = l0 == "爱" ? "取消爱" : "爱"
        XCTAssertEqual(loveItem2.label, expected, "NowPlaying 爱 toggle 未生效（菜单文案未翻转）")
    }
}
