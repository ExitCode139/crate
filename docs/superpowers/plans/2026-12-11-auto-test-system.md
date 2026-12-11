# Crate 自动化测试系统 实施计划（Phase A–C：模拟器层）

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 建成 Crate 模拟器层自动化测试系统——XCUITest 旅程套件 + 一键 harness + 自动报告，使 `docs/MANUAL_VERIFICATION.md` 中可自动化项零人工覆盖。

**Architecture:** 在现有 Xcode 工程新增 `CrateUITests` target（bundle.ui-testing）。app 加两个**纯增量可测性钩子**（accessibility 标识 + `-UITestSeed` 启动参数播种器），使 UI 测试能稳定选择元素并预置曲库。harness（shell）编排 codegen→fixtures→seed→构建→单测→UI 测试→启动门禁→报告。fixtures 由 ffmpeg 即时生成到 gitignored 目录；owner 真实样本仅经环境变量引用、永不入库。

**Tech Stack:** XCUITest（XCTest UI）· XcodeGen · ffmpeg 9.1 · iPhone 17 Pro 模拟器（iOS 26.2）· Python 3（报告解析）

**Spec:** `docs/superpowers/specs/2026-12-11-auto-test-system-design.md`（已审批）

## Global Constraints

- iOS 17+，仅 iPhone，Swift 5.9，SwiftUI；**零第三方运行时依赖**。
- 单测基线 **106/106 不可回归**；UI 测试是**独立 target**（CrateUITests），不计入单测基线。
- 可测性钩子必须**纯增量**：a11y 标识与 `-UITestSeed` 仅在测试/带参时生效，不改变生产行为。
- **隐私钉死**：owner 真实样本（`../music/`，仓库外）**永不入库、永不上传**；harness 引用走环境变量 `CRATE_REAL_SAMPLES_DIR`，入库代码零硬编码个人路径；`TestFixtures/` 与 `docs/TEST_REPORT.md` 进 `.gitignore`。
- **禁图**（服务器无 vision encoder）：UI 断言基于可访问性树/状态文本，**不基于截图**。
- xcodegen 全路径 `/opt/homebrew/bin/xcodegen`（子代理 PATH 无）；`Crate.xcodeproj/` 被 gitignore，生成物不 commit。
- 构建/测试钉死命令带 `CODE_SIGNING_ALLOWED=NO`；本 git 拒 `-a/-am` → 新文件逐个 add + `git add -u`。
- UI 文案简体中文；测试报告中文。

## Review Focus

spec 是愿景文档；以下是它未言明、最可能坑到"使用这个测试系统的人"的失败模式，各钉一个测试到归属任务：

1. **假绿（false green）**：UI 测试通过却没验证用户可见行为（同义反复/弱选择器）→ 每个旅程任务（6–8）必须断言**可观察结果**（曲目出现在列表、爱状态翻转、队列顺序），禁止只断言"不崩溃"。
2. **脆弱选择器**：坐标/位置点击随布局漂移而 flaky → Task 2 加 a11y 标识；测试**只用 a11y 标识或稳定中文文本**，禁止坐标点击。
3. **测试数据泄漏**：fixtures/seed 污染真实曲库或被 commit → Task 9 `.gitignore` + 环境变量路径；Task 5 fixtures 生成到 `TestFixtures/`（gitignored）；UI 测试 seed 用临时容器，跑完清理。
4. **导入选择器缺口**：`fileImporter` 系统文件选择器不可 XCUITest 自动化 → **不静默跳过**：报告（Task 10）把"App 内导入"标为单测覆盖（ImportServiceTests 已有）+ 手动矩阵项，不假称 UI 覆盖。
5. **矩阵过度声称**：报告把未真覆盖项标 ✅ → Task 10 报告含**显式覆盖映射**（矩阵条目 → 测试名），硬件/不可自动项标 ⏳，禁止无映射的 ✅。

---

## File Structure

```
project.yml                          修改：新增 CrateUITests target（bundle.ui-testing）
UITests/                            新建：XCUITest 套件【入库】
  CrateUITests.swift                基类：app 启动/终止、seed 编排、断言 helper
  BrowseSearchJourneyTests.swift    旅程 1：浏览 + 搜索
  PlaybackJourneyTests.swift        旅程 2：播放 + 队列 + 爱
  PlaylistEditJourneyTests.swift    旅程 3：歌单 + 元数据编辑
CrateApp/UI/AccessibilityIDs.swift  新建：a11y 标识常量 + ViewModifier（纯增量）
CrateApp/App/AppModel.swift         修改：-UITestSeed 启动参数播种（纯增量，带参才生效）
scripts/                            新建【入库】
  run-tests.sh                      一键 harness
  make-fixtures.sh                  ffmpeg 生成格式变体
  report.py                         解析 xcodebuild 输出 → Markdown 报告
TestFixtures/                       新建【gitignored】ffmpeg 即时生成音频
docs/TEST_REPORT.md                 生成【gitignored】
.gitignore                          修改：+ TestFixtures/ + docs/TEST_REPORT.md
README.md                           修改：测试章节
```

---

## Phase A — 基础与 spike

### Task 1: UITests target + 冒烟测试

**Files:**
- Modify: `project.yml`（targets 段新增 `CrateUITests`）
- Create: `UITests/CrateUITests.swift`

**Interfaces:**
- Produces: `CrateUITests` target（bundle.ui-testing，依赖 CrateApp）；基类 `CrateUITests: XCTestCase`（后续旅程继承）。

- [ ] **Step 1: project.yml 新增 target**

```yaml
  CrateUITests:
    type: bundle.ui-testing
    platform: iOS
    sources:
      - path: UITests
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: com.example.crate.uitests
    dependencies:
      - target: CrateApp
```

- [ ] **Step 2: 生成工程 + 写冒烟测试**

`/opt/homebrew/bin/xcodegen generate`，然后 `UITests/CrateUITests.swift`：

```swift
import XCTest

final class SmokeUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }
    override func tearDown() async throws {
        app = nil
        try await super.tearDown()   // iOS 26.2 SDK 坑：必须 try await super
    }
    func test_appLaunches_showsFourTabs() {
        XCTAssertTrue(app.waitForExistence(timeout: 10))
        for tab in ["歌曲", "专辑", "歌单", "文件夹"] {
            XCTAssertTrue(app.buttons[tab].waitForExistence(timeout: 5), "缺 tab：\(tab)")
        }
    }
}
```

- [ ] **Step 3: 跑冒烟测试**

Run: `xcodebuild test -project Crate.xcodeproj -scheme CrateUITests -destination 'platform=iOS Simulator,name=iPhone 17 Pro' CODE_SIGNING_ALLOWED=NO 2>&1 | tail -8`
Expected: `Executed 1 test, with 0 failures` + TEST SUCCEEDED。（若 tab 文本选择器不中，记录实际可访问性树，Step 4 修。）

> **2026-12-11 裁决（Task 1 实证后）**：无 iCloud 登录时 app 停在 OnboardingView（四 tab 不存在，见 Task 3 Step 1 裁决框）。冒烟语义重定义为**管线不变量**：launch + 主窗口存在 + a11y 树可查询（`test_appLaunches_a11yQueryable`）。四 tab 断言推迟到 Task 6 `test_browseFourTabs_showSeededTracks`（Task 3 播种器绕过门禁后恢复）。

- [ ] **Step 4: 提交**

```bash
git add project.yml UITests/CrateUITests.swift
git commit -m "test: add CrateUITests target + smoke test"
```

---

### Task 2: 可测性钩子 A — accessibility 标识

**Files:**
- Create: `CrateApp/UI/AccessibilityIDs.swift`
- Modify: `CrateApp/UI/RootView.swift`、`TrackRow.swift`、`NowPlayingView.swift`、`ImportButton.swift`、`TracksListView.swift`（挂 `.accessibilityIdentifier`）

**Interfaces:**
- Produces: `enum A11yID { static let tabTracks/tabAlbums/tabPlaylists/tabFolders, trackRowLove(trackID:), trackRowPlay(trackID:), nowPlayingLove, importButton, ... }`（String 常量）+ `View` 扩展 `.a11y(_ id: String)`。Task 6–8 的测试用这些常量做选择器。

- [ ] **Step 1: 写 AccessibilityIDs.swift**

`enum A11yID` 命名常量（tab 四项、导入按钮、TrackRow 的爱/播放按钮按 `trackID` 插值、NowPlaying 的爱/播放/下一首）+ `extension View { func a11y(_ id: String) -> some View { accessibilityIdentifier(id) } }`。

- [ ] **Step 2: 挂标识到关键交互元素**

RootView 四个 `.tabItem` 所在视图挂 tab 标识；TrackRow 爱按钮/播放按钮挂 `trackRowLove(trackID:)`/`trackRowPlay(trackID:)`；ImportButton、NowPlayingView 爱按钮挂对应常量。**纯增量**：只加 `.accessibilityIdentifier`，不改布局/逻辑。

- [ ] **Step 3: 构建验证 + 单测回归**

Run: 双构建（CrateApp/CrateShareExt，generic iOS Simulator）+ 全量单测 `Executed 106 tests, with 0 failures`。
Expected: 构建 SUCCEEDED + 106/106（钩子不破坏既有行为）。

- [ ] **Step 4: 提交**

```bash
git add CrateApp/UI/AccessibilityIDs.swift CrateApp/UI/RootView.swift CrateApp/UI/TrackRow.swift CrateApp/UI/NowPlayingView.swift CrateApp/UI/ImportButton.swift CrateApp/UI/TracksListView.swift
git commit -m "test: add accessibility identifiers for UI testing"
```

---

### Task 3: 可测性钩子 B — `-UITestSeed` 播种器 + spike 验证

**Files:**
- Modify: `CrateApp/App/AppModel.swift`（start() 路径读启动参数）
- Test: `UITests/CrateUITests.swift`（加 seed 验证用例）

**Interfaces:**
- Consumes: Task 5 的 fixtures 目录约定（`TestFixtures/` 路径经 harness 传入）。
- Produces: app 启动环境 `UITestSeed=<dir>`（XCUITest `launchEnvironment`）：start() 时若存在，**绕过 iCloud 门禁（本地曲库根）**，把 `<dir>` 内音频复制进该根并触发 Indexer 扫描。**仅带参生效**，生产启动零影响。

- [ ] **Step 1: spike 实证容器路径 + iCloud 门禁阻断点**

> ⚠️ **2026-12-11 Task 1 实证裁决**：原计划假设「模拟器无 iCloud 登录时曲库根回落到本地目录」**不成立**——实际 app 停在 OnboardingView（`AppModel.swift` ubiquityIdentityToken 门禁 → `.onboarding`），`LibraryStore.ensureLibraryFolder()` 无 ubiquity 容器直接 throw `.icloudNotSignedIn`，**无本地回落**。故 Step 2 必须处理门禁。

先跑 app（Task 1 冒烟），用 `xcrun simctl get_app_container booted com.example.crate data` 取容器路径，`find` + a11y dump 确认 onboarding 阻断点。**记录实际路径到 Task 3 报告**（决定播种目标 + 门禁绕过实现）。

- [ ] **Step 2: AppModel 加播种 + 门禁绕过分**

`start()` 顶部：`ProcessInfo.processInfo.environment["UITestSeed"]` 取值（XCUITest `launchEnvironment` 注入），非空 → **① 跳过 ubiquityIdentityToken 门禁**（直达 `.ready`，不进 `.onboarding`）**② 曲库根改用本地目录**（如 app 容器下 `Documents/Crate-Test`；实现者定，须在容器内、不依赖 ubiquity 容器）→ 复制 `<seedPath>` 内白名单格式音频到该根 → 触发 Indexer。**带参才执行**；无参走原路径（生产零影响——release 构建无此环境变量）。

- [ ] **Step 3: 写 seed 验证 UI 测试（先 FAIL）**

`UITests/CrateUITests.swift` 加 `test_seedMakesTracksAppear`：launch 时 `app.launchEnvironment["UITestSeed"] = <TestFixtures 绝对路径>`，断言"歌曲"tab 出现 fixture 曲目名。**先跑确认 FAIL**（播种器未实现）。

- [ ] **Step 4: 实现播种器 → 跑 PASS**

Run: `xcodebuild test ... -scheme CrateUITests ... -only-testing:CrateUITests/SmokeUITests/test_seedMakesTracksAppear`
Expected: FAIL → 实现 Step 2 → PASS。

- [ ] **Step 5: 单测回归 + 提交**

全量单测 106/106（播种分支不影响无参路径）。
```bash
git add CrateApp/App/AppModel.swift UITests/CrateUITests.swift
git commit -m "test: add -UITestSeed library seeder for UI testing"
```

---

### Task 4: CarPlay 模拟器注册 spike

**Files:**
- Create: `docs/superpowers/specs/2026-12-11-carplay-simulator-spike.md`（findings，入库）

**Interfaces:**
- Produces: 裁决——CarPlay UI 测试放模拟器层还是硬件日。

- [ ] **Step 1: 跑 Crate（带 CarPlay scene）于模拟器，探测 CarPlay 模拟器**

启动 app 后检查：`xcrun simctl list devices booted` 是否出现 CarPlay 配对设备；Xcode 是否注册 CarPlay 模拟器窗口（无 GUI 工具 → 用 simctl/日志探测）。

- [ ] **Step 2: 记录裁决到 findings 文档**

写明：CarPlay 模拟器是否可用 + 证据；若可用 → CarPlay 模板/导航测试入模拟器层（后续补任务）；若不可用 → CarPlay UI 归硬件日，报告标注。**诚实**：不假装能测。

- [ ] **Step 3: 提交**

```bash
git add docs/superpowers/specs/2026-12-11-carplay-simulator-spike.md
git commit -m "docs: CarPlay simulator spike findings"
```

---

### Task 5: ffmpeg fixtures 管线

**Files:**
- Create: `scripts/make-fixtures.sh`
- Modify: `.gitignore`（+ `TestFixtures/`）

**Interfaces:**
- Produces: `TestFixtures/` 内 `sample_a.m4a`/`sample_b.mp3`/`sample_c.wav`/`rejection.ape`（白名单外）+ 含中文/空格文件名用例；供 Task 3 seed 与 harness 使用。

- [ ] **Step 1: 写 make-fixtures.sh**

用 ffmpeg 从合成的静音/正弦源生成：m4a（aac）、mp3、wav 各一（短，~3s，小体积）；复制一个 `.ape`（或 ffmpeg 生成）作白名单外拒绝用例；生成含中文+空格文件名用例。**输出到 `TestFixtures/`**（脚本先 `mkdir -p`）。不依赖 owner 真实样本（真实样本仅可选 spike 用环境变量）。

- [ ] **Step 2: .gitignore 加 TestFixtures/**

- [ ] **Step 3: 跑脚本 + ffprobe 验证**

Run: `bash scripts/make-fixtures.sh && ls TestFixtures/ && ffprobe TestFixtures/sample_a.m4a 2>&1 | grep -i "Audio\|Duration"`
Expected: 文件生成；ffprobe 显示正确格式/时长；`git status` 不显示 TestFixtures/（被 ignore）。

- [ ] **Step 4: 提交**

```bash
git add scripts/make-fixtures.sh .gitignore
git commit -m "test: add ffmpeg fixtures pipeline (gitignored output)"
```

---

## Phase B — UI 旅程套件（依赖 Task 1–3、5）

> 选择器策略：只用 Task 2 的 a11y 标识或稳定中文文本；**禁止坐标点击**。seed 经 `launchEnvironment["UITestSeed"]` 指向 `TestFixtures/`。每旅程断言**用户可见结果**（Review Focus #1）。

### Task 6: 旅程 1 — 浏览 + 搜索

**Files:**
- Create: `UITests/BrowseSearchJourneyTests.swift`

**Interfaces:**
- Consumes: `A11yID` 常量、seed 机制、`CrateUITests` 基类。

- [ ] **Step 1: 写浏览测试（先 FAIL→PASS）**

`test_browseFourTabs_showSeededTracks`：seed 后逐一tap 歌曲/专辑/歌单/文件夹 tab，断言各 tab 出现 fixture 曲目/专辑名（a11y 选择器）。
`test_search_filtersTracks`：在搜索框输入 fixture 曲目名片段，断言列表只剩匹配项；清空恢复。

- [ ] **Step 2: 跑 + 回归 + 提交**

Run: `-only-testing:CrateUITests/BrowseSearchJourneyTests`，PASS。
```bash
git add UITests/BrowseSearchJourneyTests.swift
git commit -m "test: UI journey - browse and search"
```

---

### Task 7: 旅程 2 — 播放 + 队列 + 爱

**Files:**
- Create: `UITests/PlaybackJourneyTests.swift`

- [ ] **Step 1: 写播放/队列/爱测试（先 FAIL→PASS）**

`test_tapTrack_startsPlayback_showsNowPlaying`：tap `trackRowPlay(id)` → mini bar/Now Playing 出现该曲目。
`test_queueSemantics_playNext`：对某曲目"立即播放/加入队列"→ 断言队列顺序（Up Next 可见）。
`test_loveToggle_reflectsState`：tap `trackRowLove(id)` → 爱图标状态翻转；Now Playing 爱按钮状态同步（≤1s tick）。
`test_playPause_loveFromNowPlaying`：Now Playing 内播放/暂停 + 爱 toggle 生效。

- [ ] **Step 2: 跑 + 回归 + 提交**

```bash
git add UITests/PlaybackJourneyTests.swift
git commit -m "test: UI journey - playback, queue, love"
```

---

### Task 8: 旅程 3 — 歌单 + 元数据编辑

**Files:**
- Create: `UITests/PlaylistEditJourneyTests.swift`

- [ ] **Step 1: 写歌单/编辑测试（先 FAIL→PASS）**

`test_createPlaylist_addTrack`：新建歌单 → 对曲目"加入歌单"→ 歌单内出现该曲目。
`test_editMetadata_updatesTrackInfo`：打开 TrackInfoSheet 改标题 → 保存 → 列表显示新标题。
（**导入文件选择器不在此旅程**——系统 picker 不可自动化，Review Focus #4：报告标单测+手动覆盖。）

- [ ] **Step 2: 跑 + 回归 + 提交**

```bash
git add UITests/PlaylistEditJourneyTests.swift
git commit -m "test: UI journey - playlist and metadata edit"
```

---

## Phase C — Harness 与报告

### Task 9: run-tests.sh 一键 harness

**Files:**
- Create: `scripts/run-tests.sh`

**Interfaces:**
- Consumes: Task 5 fixtures、Task 3 seed、Task 1–8 测试 target。
- Produces: 单命令编排全链路；退出码 = 全链路结果；调用 Task 10 report.py。

- [ ] **Step 1: 写 harness**

顺序：`xcodegen generate` → `make-fixtures.sh` → 双构建（CODE_SIGNING_ALLOWED=NO，tail）→ 全量单测（断言 106/106）→ CrateUITests（seed 编排）→ 启动门禁（install/launch/PID/无崩溃，ad-hoc 重签先例）→ `report.py`。每步 tee 日志到 `build/test-logs/`；任一失败 → 非零退出 + 报告标注。

- [ ] **Step 2: 跑 harness 全链路**

Run: `bash scripts/run-tests.sh 2>&1 | tail -15`
Expected: 全链路绿；退出码 0；日志落 build/test-logs/。

- [ ] **Step 3: 提交**

```bash
git add scripts/run-tests.sh
git commit -m "test: add one-command test harness"
```

---

### Task 10: report.py + 矩阵自动填充 + 文档

**Files:**
- Create: `scripts/report.py`
- Modify: `.gitignore`（+ `docs/TEST_REPORT.md`）
- Modify: `README.md`（测试章节）

**Interfaces:**
- Consumes: Task 9 日志（build/test-logs/）。
- Produces: `docs/TEST_REPORT.md`（gitignored）：矩阵条目 → 覆盖映射（✅ 自动 / ⏳ 硬件·手动），**显式映射禁无据 ✅**（Review Focus #5）。

- [ ] **Step 1: 写 report.py**

解析单测/UI 测试 xcodebuild 输出（passed/failed 计数 + 用例名）+ 启动门禁结果 → 生成 Markdown：① 总览（单测 N/N、UI 测试 M/M、门禁 ✅）② 矩阵覆盖映射表（`MANUAL_VERIFICATION.md` 每条 → 测试名或 ⏳ 原因）③ 导入选择器缺口诚实标注。

- [ ] **Step 2: .gitignore + README**

`.gitignore` 加 `docs/TEST_REPORT.md`；README 加"自动化测试"节（harness 用法 + 两层模型 + fixtures/隐私说明）。

- [ ] **Step 3: 跑 harness 生成报告 + 核对**

Run: `bash scripts/run-tests.sh && cat docs/TEST_REPORT.md | head -40`
Expected: 报告生成；映射表无无据 ✅；`git status` 不含 TEST_REPORT.md。

- [ ] **Step 4: 提交**

```bash
git add scripts/report.py .gitignore README.md
git commit -m "test: add report generator + matrix coverage mapping"
```

---

## 范围外（后续计划）

- **Phase D**（自愈 fix loop + 独立评审 + 定时回归）：本计划交付后另立计划。
- **Phase E**（硬件日脚本：真车/真机/真 iCloud）：需 owner 在场 + 设备，另立计划。
- **CarPlay UI 测试**：取决于 Task 4 spike 裁决；若模拟器可用，补任务。

## Self-Review 记录

- **Spec 覆盖**：G1（UITests target→Task 1–8）、G2（harness→Task 9）、G3（报告→Task 10）、G6（硬件日→范围外，后续）、D2（fixtures 隐私→Task 5/9/10）、D3（ffmpeg→Task 5）、D4（iCloud 提前→Task 3 seed + 报告标硬件项）、D5（CarPlay spike→Task 4）、D7（存放→File Structure 全入库/生成物分离）✅。
- **步骤扫描**：每步单一动作 + 可检结果；UI 选择器留给 implementer 合理选择（Review Focus #2 钉约束）。
- **类型一致**：`A11yID` 常量、`-UITestSeed`、`TestFixtures/`、`report.py` 跨任务命名一致。
- **Review Focus**：5 项各钉测试到归属任务（#1→6–8 断言、#2→Task 2、#3→5/9、#4→Task 10、#5→Task 10）。
- **比例**：计划 ~250 行 vs spec ~90 行；UI 旅程步骤为行为级（选择器细节留 implementer），非逐行转录。