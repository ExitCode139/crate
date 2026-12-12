# Crate

自用 iOS 音乐播放器。音频文件在自有 iCloud Drive（`iCloud Drive/Crate/`）**单份存储**，元数据与歌单经 CloudKit 私有库同步——与任何流媒体账户体系解耦，不依赖任何第三方服务器。

## 为什么

1. **Apple Music 本地下载绑定账户**：切换 Apple ID 会清空已下载音乐。Crate 是独立 App、自有存储，切多少次账户曲库都不受影响。
2. **作品不流向第三方**：未发布/原创作品只存在于"自己的设备 ↔ 自己 Apple ID 的 iCloud"。无后端服务、无第三方 SDK、无统计上报。
3. **CarPlay 是一等场景**：车机 UI、后台播放、锁屏/控制中心控制都是核心需求而非附加功能。

## 功能（v0.1）

**曲库与导入**
- 歌曲 / 专辑 / 歌单 / 文件夹四个浏览维度 + 即时本地全文搜索（标题/艺人/文件夹名）
- 格式支持：WAV / AIFF / AAC / M4A / MP3 / FLAC / ALAC
- 导入路径：iCloud Drive / 文件 App、AirDrop + Share Extension、App 内导入
- 元数据导入时自研解析：ID3v2 / WAV / MP4 ilst 标签（零第三方依赖）；封面支持内嵌 / sidecar / 占位图
- 文件缺失**绝不静默删除**：标记"缺失"状态，用户确认后才清理

**播放**
- AVPlayer 手动队列管理：立即播放 / 加入队列 / 下一首；重复 / 随机；Up Next 跨设备同步
- Now Playing 页；锁屏 / 控制中心 / Siri 三通道控制（含"喜欢"按钮，与 App 内状态同步）
- 后台播放（AVAudioSession `.playback`）
- 音频会话自愈：拔出耳机/蓝牙/CarPlay 自动暂停；来电等中断结束后自动续播（用户手动暂停过则尊重不续播）
- ReplayGain：后台响度分析（RMS -18 dBFS 目标），播放时自动响度均衡

**CarPlay**
- 歌单 + 浏览两个 Tab、Now Playing 模板、列表顶部常驻"嘿 Siri"入口
- 车机连接自动预取：先下载排队曲目、**不自动起播**；只播本地/已缓存文件
- 播放中断连/重连干净恢复；连接期间触发逐出自动重下

**Siri**
- `INPlayMediaIntent` 媒体意图（"嘿 Siri，播放……"）

v1 明确不做：EQ、歌词、无缝/crossfade、Apple Watch、Widget、Shortcuts、Mac App。

## 工作原理

- **音频文件**：`iCloud Drive/Crate/` 单份存储，靠 iCloud 自身跨设备同步；每首歌本地状态可见（在设备上 / 下载中 / 按需），歌单级"保留在设备上"
- **元数据 / 歌单**：NSPersistentCloudKitContainer（Core Data + CloudKit 私有库），实体 Track / Playlist / PlaylistItem / QueueStateRecord
- **零第三方运行时依赖**：解析、播放、同步全部基于系统框架

## 技术栈

iOS 17+（仅 iPhone）· Swift 5.9 · SwiftUI · AVFoundation · Core Data + CloudKit · CarPlay framework

## 项目结构

```
CrateApp/
  App/        应用入口、AppModel（音频会话、生命周期、路由/中断自愈）
  Library/    导入、索引、元数据解析、本地状态跟踪、对账、删除
  Playback/   PlayerCoordinator、AVPlayerEngine、队列、Up Next、预取、ReplayGain
  CarPlay/    Scene delegate、模板、连接预取协调
  UI/         SwiftUI 视图（浏览、Now Playing、元数据编辑等）
  Models/     Core Data 模型（Crate.xcdatamodeld）
CrateShareExt/  Share Extension（共享面板导入音频）
Shared/       App Group 交接协议（主 App ↔ Extension）
Tests/        单元测试（XCTest）
docs/         设计文档 + 手动验证矩阵
```

## 构建

克隆后需先用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 生成工程（`Crate.xcodeproj` 不入库）：

```bash
brew install xcodegen   # 如未安装
xcodegen generate
```

构建与测试（无签名即可跑模拟器）：

```bash
# 构建（CrateShareExt 同理换 scheme）
xcodebuild -project Crate.xcodeproj -scheme CrateApp \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build

# 全量测试
xcodebuild -project Crate.xcodeproj -scheme CrateApp \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGNING_ALLOWED=NO test
```

## 自动化测试

**一键 harness**（`scripts/run-tests.sh`）：单命令编排全链路——xcodegen → fixtures → 双构建 → 全量单测 → 容器重置 → UI 测试 → 启动门禁 → 报告生成。每步日志落 `build/test-logs/<时间戳>/`（含机读 `summary.json`），任一失败非零退出并在结尾摘要列出失败步骤。

```bash
bash scripts/run-tests.sh                      # 默认 iPhone 17 Pro
CRATE_TEST_UDID=<UDID> bash scripts/run-tests.sh   # 或位置参数覆盖设备
```

**两层测试模型**：

- **模拟器层（零人工）**：全量单元测试 + UI 旅程测试（浏览/搜索、播放/队列/爱、歌单/元数据）+ 启动门禁。日常回归全绿 = 逻辑层无回归。
- **硬件日层（owner-as-actuator）**：真车 CarPlay / 真 iCloud / 真机系统 UI（锁屏/控制中心/Share 面板/路由变更）不可模拟器自动化——按 [docs/MANUAL_VERIFICATION.md](docs/MANUAL_VERIFICATION.md) 真机逐条执行；`v0.1` tag 待该矩阵勾完。

**fixtures 与隐私**：UI 测试音频由 `scripts/make-fixtures.sh` 从合成源（ffmpeg 正弦）即时生成到 `TestFixtures/`（gitignored，幂等），不依赖也不包含真实样本。**真实样本永不入库**——可选 spike 才经环境变量 `CRATE_REAL_SAMPLES_DIR` 指向本机真实音频目录。

**测试报告**：`docs/TEST_REPORT.md`（gitignored，harness 每次运行再生）——总览计数 + 手动验证矩阵逐条覆盖映射（✅ 自动 / ⏳ 硬件日·手动，显式映射禁无据 ✅）+ 诚实标注节。单独生成：`python3 scripts/report.py`（默认解析 `build/test-logs/latest`）。

## 首次运行前（owner 配置）

仓库内是占位标识符，真机运行前需在 `project.yml` 中替换：

1. **Bundle ID**：`com.example.crate` → 自己的前缀（连带 App Group `group.com.example.crate`、iCloud 容器 `iCloud.com.example.crate`、ShareExt `com.example.crate.shareext`）
2. **Xcode Development Team**
3. **Capabilities**：App Groups、iCloud（CloudKit + Ubiquity 容器）；CarPlay audio entitlement 需向 Apple 申请，获批前 CarPlay 仅模拟器验证
4. 替换后重新 `xcodegen generate`

## 状态

- **v0.1 代码完成**：17 个任务全部收口，106/106 单元测试绿，双 target 构建通过
- **待真机验证**：见 [docs/MANUAL_VERIFICATION.md](docs/MANUAL_VERIFICATION.md)（真车 CarPlay / 真 iCloud / 三通道控制全矩阵）
- `v0.1` tag 待验证矩阵勾完后打出

## 文档

- [设计文档](docs/superpowers/specs/2026-11-24-crate-design.md)：动机 / 目标 / 非目标 / 架构裁决
- [手动验证矩阵](docs/MANUAL_VERIFICATION.md)：发版前真机验证清单