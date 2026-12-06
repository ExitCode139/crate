# Crate v0.1 手动验证矩阵（MANUAL_VERIFICATION）

> **v0.1 tag gate（R4 钉死）**：`v0.1` tag 仅在本矩阵**全部条目勾完**后打出（plan Step 5）。
> 勾完是 owner 侧动作（真车 CarPlay + 真 iCloud + 真机），implementer 未提前打 tag。
> 执行方式：真机逐条勾选；任一条不通过 → 记录问题 → 修复并回归单测（plan Step 4）→ 重勾该条。

## 验证条目（plan Step 3 verbatim，R3 收录）

- [ ] 首次启动全流程（含未登录 iCloud 引导——Review Focus #5）
- [ ] Mac Finder 拖 DAW 工程文件夹 → iPhone 自动出现为专辑（含 cover.jpg 识别）
- [ ] AirDrop / Share Extension / App 内导入三条路径各走一遍
- [ ] **Review Focus #2**：Mac 删掉队列中的文件 → "缺失"状态可见、播放干净跳过不崩溃
- [ ] **Review Focus #3**：慢网导入大 WAV，进度可见、其他操作不阻塞
- [ ] 无线 CarPlay 上车自动连接 → 预取发生（下载指示）、不起播；手动点歌即播
- [ ] **Review Focus #4**：播放中无线断开/重连 → 继续或干净恢复、不重复起播
- [ ] **Review Focus #1**：CarPlay 连接期间触发逐出 → 自动重下、切歌不卡死
- [ ] 锁屏/控制中心/Siri 三通道控制一致
- [ ] iCloud 空间不足报错路径

## T17 追加条目（借鉴三件套，owner 真机验证）

- [ ] 播放中拔耳机/蓝牙 → 音乐自动暂停（不从外放轰出）；中断（来电/Siri 抢占）结束后自动续播；[可选] 插回 → 自动续播（v1 默认不做）
- [ ] 锁屏/控制中心"正在播放"卡片"爱"按钮 → toggle lovedAt，状态与 App 内 TrackRow 同步（≤1s）
- [ ] CarPlay 歌单/浏览列表顶部"嘿 Siri"入口 → 点按起 Siri 语音播放

## 已知限制（各任务移交，owner 矩阵执行时需知悉）

| # | 来源 | 限制 |
|---|------|------|
| 1 | T14 R13 | CarPlay 长按菜单 SDK 原语缺口：enqueue/love 已实现为静态函数，无 UI 触发点（触发点待裁：T15 Siri / 另裁） |
| 2 | T11 M3 | mini bar 49pt 底部定位需真机实测 |
| 3 | T12 | interleaved PCM 覆盖观察 |
| 4 | T13 | 真实下载完成后自动播 |
| 5 | T8 C1 | Indexer 徽标归因观察 |
| 6 | T15 | 语音 "Hey Siri" 真机验证（模拟器仅 launch 门禁） |

## 验证分工（R6 诚实分列）

- **BLOCKED（owner 承接）**：真车 CarPlay / 真 iCloud / 三通道控制 / Review Focus 全部 = 本矩阵本体。
- **implementer 侧可验（命令证据，禁读图片）**：模拟器 launch 门禁（install/launch exit=0、PID 存活、无当日崩溃）+ 构建/测试证据——见 `.superpowers/sdd/2026-11-24-crate/task-16-report.md`。