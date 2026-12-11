# Crate 自动化测试系统设计文档

- 日期：2026-12-11
- 状态：**已审批**（owner 2026-12-11 通过；D7 存放位置裁决同日补入）
- 起源：owner 希望"AI 全程策划 + 实施 + 测试 + 修复，零人工干预"的闭环；受 AI 自主开发游戏的启发

## 1. Intent & Why

当前 v0.1 验证矩阵（`docs/MANUAL_VERIFICATION.md`）依赖 owner 逐条手动执行。本系统目标：

1. 把矩阵中**可自动化的部分全部吃掉**，owner 手工验证量缩到最小
2. 模拟器层实现**真·零人工**：我策划、实施、跑测试、修复、写报告，owner 不参与
3. 硬件日（owner 抱设备到车上/真机）实现**最小人工**：owner 当"人肉执行器"（发动车、车机点击、插拔），其余全归我
4. 能提前测的全部提前测（owner 指令：现场 unpredictable，提前解决）

## 2. Goals / Non-goals

**Goals**
- G1 XCUITest UI 测试套件（当前 0 个，最大缺口）：导入→浏览→队列→播放→爱→歌单→搜索→编辑全旅程
- G2 一键 harness：codegen → fixtures → 构建 → 106 单测 → UI 测试 → 启动门禁 → 自动报告
- G3 报告生成器：Markdown，自动填充矩阵中可自动项，硬件项标 pending
- G4 自愈 fix loop：测试失败 → 诊断 → 修复 → 重跑（独立子代理交叉评审替代人工评审）
- G5 定时回归（可选，调度工具）
- G6 硬件日脚本：复用同一 harness 与报告格式

**Non-goals**
- 不替代真车/真 iCloud/物理外设的物理验证（本质不可能）
- 不做 App Store 发布自动化、不做云端 CI（仅本机）
- 不上传 owner 真实音频样本到任何远端

## 3. 两层模型（owner 已接受，2026-12-11）

| 层 | 人工参与 | 覆盖 | 依赖 |
|---|---|---|---|
| **模拟器层** | 真·零人工 | 矩阵 ~75%：导入/浏览/队列/播放/爱/歌单/搜索/CarPlay UI 逻辑 | iPhone 17 Pro 模拟器、iOS 26.2 SDK、ffmpeg |
| **硬件日** | owner 在场当执行器 | 剩余 ~25%：真 CarPlay 连接/预取/嘿 Siri、真 iCloud 同步、路由变化、真机性能 | owner iPhone（已登录 iCloud）+ Team 签名 + 真车 |

两层共用同一 harness 与报告格式；硬件日脚本直接复用模拟器层测试资产。

## 4. 关键决策

- **D1 两层模型**：owner 接受（2026-12-11 对话）。纯模拟器 = 真零人工；硬件日 = 最小人工。互补，非二选一。
- **D2 fixtures 策略（隐私钉死）**：
  - 入库测试：代码内生成（`WAVFixtures.swift` 先例）+ ffmpeg 即时生成到 **gitignored** `TestFixtures/`
  - owner 真实样本（`../music/`，仓库外，8 文件 239MB：6 FLAC + 1 WAV + 1 APE）：**仅本机真实 E2E spike 使用，永不复制入库、永不上传**（仓库外 + .gitignore 双保险）
  - 样本的中文文件名/空格/大 WAV（47MB）/APE（白名单外）恰是好的边缘测试用例
- **D3 格式转换**：ffmpeg 9.1 可用（`/opt/homebrew/bin/ffmpeg`），用于生成 mp3/m4a/aac 测试变体 + APE 拒绝用例
- **D4 iCloud 提前测**：
  - 可提前（无账号）：文件层导入/逐出/下载路径（mock/fixture）、同步逻辑、错误路径（iCloud 不可用/空间满）、harness 就绪
  - 需账号：真实 CloudKit 同步、真实 ubiquity 容器 → 可选**专用测试 Apple ID**（模拟器，owner 未承诺提供）；否则归硬件日（owner 手机已登录）
- **D5 CarPlay 模拟器 spike 先行**：本机核实无独立组件（simctl 无 CarPlay 设备类型、Xcode 包内无组件）；Crate 已声明 CarPlay scene，跑起来看是否动态注册。能跑 → CarPlay UI 逻辑入模拟器层；不能 → 归硬件日。
- **D6 自验证盲区缓解**：测试从行为矩阵（用户可见行为）出发而非实现；独立子代理交叉评审；诚实标注不可消除部分。
- **D7 测试代码存放位置（owner 问询，2026-12-11 裁决）**：**存项目仓库内**，不新建 repo、不纯本地。理由：UI 测试与被测 app 共同进化（UI 改→测试改），分仓 = 跨仓库协调 + Xcode target 跨仓引用别扭；测试代码需版本控制。真正留本地的只有生成物（fixtures/报告）。隐私：harness 引用真实样本走环境变量 `CRATE_REAL_SAMPLES_DIR`，入库代码零硬编码个人路径；样本文件永在仓库外。

## 5. 系统组件

```
Crate.xcodeproj（project.yml 新增 target CrateUITests，type: bundle.ui-testing）
UITests/             XCUITest 套件（用户旅程脚本）【入库】
scripts/
  run-tests.sh       一键 harness（codegen→fixtures→build→unit→ui→gate→report）【入库】
  make-fixtures.sh   ffmpeg 生成格式变体【入库】
  report.py          解析 xcodebuild 输出 → Markdown 报告（矩阵自动填充）【入库】
TestFixtures/        gitignored；ffmpeg 即时生成的测试音频【不入库】
docs/TEST_REPORT.md  gitignored；每次运行生成（可自动项 ✅ / 硬件项 ⏳）【不入库】
Tests/               现有 106 单测，不动
```

## 6. 实施顺序

- **Phase A（spike，半天内）**：① CarPlay 模拟器动态注册实证 ② XCUITest 在 iPhone 17 Pro 模拟器跑通最小用例 ③ ffmpeg fixtures 生成验证
- **Phase B**：XCUITest 核心旅程套件（导入/浏览/队列/播放/爱/歌单/搜索）
- **Phase C**：harness + 报告生成器 + 矩阵自动填充
- **Phase D**：自愈 fix loop + 独立评审 + 定时回归（可选）
- **Phase E**：硬件日脚本（真机 + 真车，复用 harness；owner 执行器手册）

## 7. 边界（诚实披露）

- **物理边界**：真车 CarPlay 渲染/无线连接握手/嘿 Siri 语音链路、物理外设插拔、真机性能——硬件日 by owner 在场
- **iCloud 边界**：真实同步需账号会话；模拟器无账号则归硬件日
- **自验证盲区**：AI 给 AI 代码写测试可能共享盲区；D6 缓解但不消除

## 8. 资源与约束

- owner 样本 `../music/`（仓库外，永不上传）；ffmpeg 9.1；iPhone 17 Pro 模拟器（iOS 26.2）
- 硬件日后续需要：owner iPhone + Development Team（签名）
- 测试基线 106/106 不可回归；新 UI 测试不计入单测基线（独立 target）
- 禁图（服务器无 vision encoder）；UI 测试断言基于可访问性树/状态，不基于截图