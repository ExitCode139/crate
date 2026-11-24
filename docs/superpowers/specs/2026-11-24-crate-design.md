# Crate — iOS 本地音乐播放器设计文档

- 日期：2026-11-24
- 状态：待审批（Draft）
- App 名称：**Crate**（owner 确认，2026-11-24）

## 1. Intent & Why

Crate 是一个自用 iOS 音乐播放器，为 owner（一名音乐人）解决三个问题：

1. **Apple Music 本地下载绑定账户**：切换 Apple ID 会清空已下载音乐，每次都要重新下载（流量 + 时间）。Crate 是独立 App、自有存储，与任何流媒体账户体系完全解耦——切多少次账户曲库都不受影响。
2. **作品不能流向第三方服务器**：owner 的未发布/原创作品只能存在于"自己的设备 ↔ 自己 Apple ID 的 iCloud"。不引入任何自建或第三方的后端服务、SDK、统计上报。
3. **CarPlay 是一等场景**：开车听歌是核心使用场景之一，车机 UI、后台播放、锁屏/控制中心控制都是核心需求而非附加功能。

## 2. Goals（v1）

- G1 导入音频文件入曲库：WAV / AAC(m4a) / MP3 为主，AVFoundation 支持的其他格式可正常播放
- G2 文件在 owner 的 iCloud Drive 专属文件夹中**单份存储**，靠 iCloud 自身跨设备同步
- G3 曲库浏览：歌曲 / 专辑 / 歌单 / 文件夹四个维度 + 即时本地全文搜索（标题/艺人/文件夹名）
- G4 完整播放体验：队列语义（立即播放/加入队列/下一首）、重复/随机、Up Next、Now Playing 页、锁屏与控制中心控制、后台播放
- G5 CarPlay：歌单 + 浏览两个 Tab、Now Playing、Siri 集成、车机连接自动预取
- G6 元数据管理：导入时读取 ID3/WAV/MP4 标签，可手动编辑；封面（内嵌 / sidecar / 占位图）
- G7 存储管理：每首歌本地状态可见（在设备上/下载中/按需）、歌单级"保留在设备上"
- G8 ReplayGain：后台分析文件响度，播放时自动调整音量

## 3. Non-goals（v1 明确不做）

| 项 | 说明 |
|---|---|
| EQ 均衡器 | owner 确认推迟到后续迭代；播放器层协议隔离，届时换 AVAudioEngine 不影响上层 |
| 真无缝播放 / crossfade | 同上，后续迭代 |
| 歌词显示（含 CarPlay） | 系统对驾驶中文字展示限制严，参考 App 也未落地 |
| Apple Watch / Widget / Shortcuts | 不影响核心闭环 |
| Mac 端独立 App / Finder 扩展 | Finder 拖拽已免费覆盖 Mac 管理需求 |
| 任何第三方云服务、账号体系、流媒体源 | 隐私硬约束（见 Anti-goals） |
| 车内搜索 UI | CarPlay 无文本输入，用 Siri 代替（参考 App 通用做法） |

## 4. Anti-goals（技术上做成了也算失败的事）

- A1 **文件双份存储**：大 WAV 母带双倍占 iCloud 空间，不可接受
- A2 **CarPlay 切歌卡在等下载**：车内体验必须是"播本地/已缓存"，参考 App（VLC、play:Sub、CLAUDIO、iPlayer）全部如此
- A3 **作品离开 owner Apple ID 生态**：任何上传到第三方服务器的行为都是失败
- A4 **曲库数据静默丢失**：文件被删/逐出后记录必须可见地标记，不允许无声消失

## 5. Constraints

- C1 数据链路仅限"owner 设备 ↔ owner Apple ID 的 iCloud"（iCloud Drive + CloudKit 私有数据库）
- C2 CarPlay 音频权限尚未申请（owner 已有付费开发者账户，2026-11-24 确认）——**实施计划第一件事就是提交申请**；前置时间 = Apple 审批周期
- C3 大文件：WAV 母带可达数百 MB。必须支持按需下载、后台预取。（背景知识：CKAsset 单文件官方支持至 50GB，Apple 工程师 2026-05 确认；但 v1 音频不走 CKAsset，走 iCloud Drive 文件夹）
- C4 iOS 存储紧张时会逐出（evict）iCloud Drive 文件的本地副本 → 必须有"播放前确保可用 + 被逐出后自动重下"机制。注意：iOS **没有**公开的 per-file "pin/防逐出" API，"保留在设备上"只能实现为主动下载 + 监控 + 自动恢复
- C5 CarPlay UI 模板化（CPTabBarTemplate / CPListTemplate 等），无自由布局、无文本输入
- C6 分发：v1 自用，dev build 或 TestFlight 即可，不上架 App Store
- C7 v1 仅面向 iPhone，不考虑 iPad（owner 确认 2026-11-24）；数据模型保持设备无关，将来加 iPad 构建无需迁移

## 6. Approaches（考虑过的方式与选择）

### A. iCloud Drive 文件夹当曲库之家（原地读取，索引仅本地）
App 指定 owner iCloud Drive 里的专属子文件夹为曲库；文件单份；扫描建本地索引；歌单只存本机。
- ✅ 文件单份；Mac Finder 零成本管理；AirDrop/Finder 习惯直接映射
- ❌ 歌单不跨设备同步

### B. App 自管 CloudKit 曲库（复制进 App）
导入时把文件作为 CKAsset 复制到 owner 私有 CloudKit 数据库；元数据 + 歌单走 Core Data + CloudKit。
- ✅ "App 拥有全部"模型最干净，跨设备一致性最好
- ❌ **文件双份存储**（iCloud Drive 原件 + CloudKit 副本），对大 WAV 是真实成本；上传进度/配额错误等更多活动部件

### C. 混合（✅ owner 选定，2026-11-24）
文件同 A——单份存于 owner iCloud Drive 的 App 专属子文件夹；索引、歌单、队列状态是小记录，走 Core Data + NSPersistentCloudKitContainer 跨设备同步。
- ✅ 大文件不双倍存储；Mac Finder 直接管理；各设备间歌单与整理结果一致（v1 UI 仅 iPhone，见 C7）
- ❌ 需要"文件夹为准"与 CloudKit 元数据对账（Finder 删文件 → 记录标记 missing，不静默删除）；逐出处理同 A

**选择理由**：owner 的两个核心约束——大 WAV 母带 + Mac 工作流——都指向"文件应住在 iCloud Drive、只有一份"；歌单是小数据值得同步。B 的双倍存储是真实成本，A 丢失跨设备一致性。

## 7. 架构与关键设计

### 7.1 存储布局（owner 确认的模型）
```
iCloud Drive/
└── Crate/                    ← 曲库根文件夹（首次启动创建；设置里可查看/打开）
    ├── [DAW 工程名]/          ← 子文件夹 = 专辑/项目
    │   ├── track01.wav
    │   └── cover.jpg         ← 可选 sidecar 封面
    └── loose.mp3             ← 散落单文件 → "未整理"智能歌单
```

- **文件夹扫描是文件存在性的唯一事实来源**（source of truth）
- 写入用 NSFileCoordinator 协调；`startMonitoringUbiquitousItemChanges` 监听全设备变化（Mac 拖入新文件 → 自动更新索引）
- 导入语义：把所选文件/文件夹**复制**进曲库根目录（保留相对结构），原件由用户自行处理
- App 内删除歌曲/文件夹：`FileManager.trashItem` 移入 iCloud Drive 废纸篓（可恢复），确认弹窗显示大小；删除后走对账流程清理记录

### 7.2 数据模型（Core Data + NSPersistentCloudKitContainer，私有数据库）

- `Track`：id、title、artist、album、year、genre、duration、relativePath（相对曲库根）、fileName、fileSize、format、localState（onDevice / downloading / onDemand / missing）、replayGainDB、lovedAt、addedAt、lastPlayedAt、coverArtData（external storage）
- `Playlist`：id、name、isSmart、smartRule、createdAt；有序 Track 引用
- 智能歌单（计算型，不落库为记录）：最近添加 / 最近播放 / 未整理 / 我爱的
- 冲突解决：last-write-wins
- **对账规则**（防 A4）：文件夹扫描后无对应文件的记录 → 标记 `missing`，UI 显示"文件缺失"，用户确认后清理；绝不静默删除
- 专辑归并优先级：同文件夹内 ID3 album 标签一致时用它 > 否则用文件夹名

### 7.3 导入流程（三条路径 + App 内，owner 确认）

1. **Mac Finder 拖入** `iCloud Drive/Crate/` —— 零代码，ubiquity 通知触发索引更新
2. **AirDrop → "文件"App → 移入曲库文件夹** —— 两步，零代码
3. **Share Extension「共享到 Crate」** —— iPhone 端主路径。v1 实现：Extension 把文件写入 App Group 共享容器并标记待导入；主 App 下次启动/前台时处理（本地复制 → 移入 iCloud Drive 曲库文件夹 → 更新索引）。不做"App 未打开时后台完成导入"，自用场景可接受
4. **App 内导入**：UIDocumentPicker（多选 + 整文件夹），复制进曲库文件夹

元数据提取在导入完成后**后台进行**：ID3v2/ID3v1、WAV fmt+INFO chunks、MP4 ilst atoms；解析失败时回退文件名启发式（如 "Artist - Title"）。封面优先级：内嵌 art > 同目录 `cover.jpg` > 生成文字占位图。全部字段可手动编辑。

### 7.4 播放引擎（v1 = AVQueuePlayer，owner 确认推迟 EQ/无缝）

- **AVQueuePlayer** + AVAudioSession `.playback`；播放器层封装为协议 `PlaybackEngine`，后续换 AVAudioEngine（gapless/EQ）不影响上层
- ReplayGain：后台用低优先级队列分析响度（算法由 builder 定：EBU R128 或简化 RMS/peak），存 `replayGainDB`；切歌时调整 player volume 应用（AVPlayerItem 无独立音量，需在曲目切换点设置）
- 队列语义：立即播放（替换队列）/ 加入队列 / 下一首；重复 off/one/all；随机；Up Next 列表可拖动排序、移除
- Now Playing 页：大封面、进度条、prev/play/next、随机/重复、心形收藏、AirPlay 输出选择
- 锁屏 + 控制中心：MPRemoteCommandCenter（play/pause/next/prev/seek/shuffle/repeat）+ MPNowPlayingInfoCenter（封面/元数据/进度）；方向盘按键直接生效
- 后台播放：锁屏/切 App 不断播；队列状态持久化，重启后恢复
- 队列状态同步范围（builder 决定）：Up Next 列表 + 重复/随机模式跨设备同步；播放位置不做跨设备连续同步，各设备恢复时从曲目起点开始

### 7.5 CarPlay（一等公民，owner 确认两个 Tab）

```
CPTabBarTemplate
├── Tab "歌单": 歌单列表 → 歌曲列表
├── Tab "浏览": 专辑(带封面缩略图) / 文件夹树 → 歌曲列表
└── Now Playing: 系统常驻 mini player（iOS 27+）/ CPNowPlayingTemplate（旧车机）
```

- 点歌曲 = 立即播放；长按上下文菜单：加入队列、爱
- **车内不做搜索**——Siri：INMediaUserContext + 媒体意图（"播放 XX 的 YY"），参与系统 App Selection
- **车机连接自动预取**（防 A2，全方案最关键交互）：`CPTemplateApplicationSceneDelegate.sceneDidConnect` → 后台下载当前队列接下来 5 首（不在本地的）；普通场景切歌时预取后续 2–3 首
- 主要连接方式：iPhone **无线自动连接**车机（owner 日常场景，车内同时运行导航 App）→ 连接时预取是必由路径而非优化项；连接/断开循环中播放必须无缝（队列恢复、不重复起播）
- 连接时不自动开始播放（builder 决定）：只做预取 + 就绪，避免上车瞬间或导航语音播报时意外出声

### 7.6 存储管理与逐出处理（防 A2/A4）

- 每首歌状态徽标：在设备上 / 下载中 x% / 按需 / 缺失
- "保留在设备上"（歌单级或单曲级）= 主动 `startDownloadingUbiquitousItem` + 监控逐出事件 + 自动重下；设置页文案需说明系统"优化 iPhone 储存空间"可能仍会触发逐出，App 会自动恢复
- **播放前确保可用**：要播的歌不在本地 → 开始下载并显示进度（不静默失败）
- 存储管理页：总占用、每首歌状态、批量操作（全部下载到设备 / 删除本地副本释放空间）

### 7.7 首次启动

1. 未登录 iCloud → 引导登录（核心功能依赖 iCloud，无法降级为纯本地模式——这是设计决定：v1 不做纯本地 fallback）
2. 创建 `iCloud Drive/Crate/` 文件夹（或用户选择已有文件夹作为曲库根）
3. 扫描 + 元数据提取带进度条；期间可先听已就绪的歌

## 8. 技术栈与工程结构

- Swift、SwiftUI，iOS 17+（builder 可按 API 需要微调下限）
- AVFoundation（AVQueuePlayer / AVAudioSession）、MediaPlayer（MPRemoteCommandCenter / MPNowPlayingInfoCenter）
- Core Data + NSPersistentCloudKitContainer（元数据同步；不用 SwiftData——其 CloudKit 支持尚不成熟，此为 builder 决定）
- FileManager ubiquity APIs + NSFileCoordinator（文件层）
- CarPlay framework、SiriKit intents（INMediaUserContext + 媒体意图）
- Share Extension target（导入入口，App Group 共享容器）
- **零第三方依赖**（隐私硬约束 C1/A3 的直接推论）

```
Crate.xcodeproj
├── CrateApp/            主 App
│   ├── App/             入口、Scene 配置、CarPlay scene delegate
│   ├── Models/          Core Data model + 领域模型
│   ├── Library/         文件夹扫描、导入、元数据解析、对账
│   ├── Playback/        PlaybackEngine 协议、AVQueuePlayer 实现、队列管理、ReplayGain
│   ├── UI/              SwiftUI（Tab：歌曲/专辑/歌单/文件夹；Now Playing；设置）
│   ├── CarPlay/         template 构建、预取逻辑
│   └── Sync/            CloudKit container 配置、冲突处理
├── CrateShareExt/       Share Extension
└── Tests/               单元测试（元数据解析、队列逻辑、对账规则）
```

UI 文案默认简体中文（owner 使用习惯），架构上支持本地化但 v1 不做多语言。App 图标 v1 用占位图，后续单独设计。

## 9. 留给 builder 的决定

- Core Data schema 细节（索引、fetch request 设计）
- 各格式元数据解析器的边界情况处理（ID3v1 编码问题、无 INFO chunk 的 WAV → 文件名回退规则的具体实现）
- ReplayGain 算法选型与性能预算（后台低优先级，不阻塞导入完成；大文件分析时长需实测）
- UI 视觉细节（配色、暗色模式、布局）——遵循 Apple HIG，无特殊品牌要求
- 错误处理文案（未登录 iCloud、iCloud 空间不足、文件缺失、CarPlay 权限未获批等）
- 测试策略：单元测试覆盖元数据解析 / 队列逻辑 / 对账规则；CarPlay 与 iCloud Drive 行为靠手动验证清单

## 10. 外部依赖与风险

| 项 | 说明 | 缓解 |
|---|---|---|
| CarPlay entitlement 审批 | owner 已有付费开发者账户（确认）；未申请过，仅剩 Apple 审批周期 | 实施计划第一步提交申请；获批前用模拟器/真机验证其余功能 |
| iCloud Drive 逐出行为 | 系统策略不可控（C4） | 播放前确保可用 + 监控自动重下 + 文案管理预期 |
| 大文件首次同步慢 | 数百 MB WAV 上传依赖网络 | 导入即开始后台上传，进度可见；不阻塞其他操作 |
