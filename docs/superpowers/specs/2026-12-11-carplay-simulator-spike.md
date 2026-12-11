# CarPlay 模拟器 spike — findings（Task 4，2026-12-11）

> 纯调研 spike，不改代码。目的：裁决 CarPlay UI 测试放**模拟器层**还是**硬件日**（设计文档 D5）。
> 方法：全部基于命令输出/系统日志探测，未读取任何截图。诚实原则：测不了就如实写。

## 裁决（TL;DR）

**CarPlay UI 测试归硬件日**（owner 侧手动视觉验证），模拟器层不可自动化。

依据三条（均有实证，见下）：
1. **无 CLI 触发入口**：`simctl` 无 carplay 子命令、无 CarPlay 设备类型；启用 CarPlay 屏幕的 API（`enableCarPlay:`）是 Simulator.app / SimulatorKit 私有接口，只由 Xcode GUI / IDE 路径驱动。
2. **车机侧与手机侧不自动连接**：手动 kickstart 模拟器内的 CarPlay.app（车机侧）能跑起来，但与正在前台运行的 CrateApp（手机侧 CarPlay scene）之间**零连接活动**——连接握手需要 GUI/IDE 触发。
3. **XCUITest 进程模型限制**：车机头窗口属于 CarPlay.app 进程；XCUITest 辅助树只覆盖被测 app（CrateApp）的窗口。即使 Xcode GUI 打开了 CarPlay 模拟器，头单元 UI 也只能人眼看/手点，无法纳入零人工自动化。

## 前提事实：app 已正确声明 CarPlay scene（spike 前提成立）

| 位置 | 内容 |
|---|---|
| `CrateApp/Info.plist` L37–45 | `UIApplicationSceneManifest` → `CPTemplateApplicationSceneSessionRoleApplication` → scene class `CPTemplateApplicationScene`，delegate `$(PRODUCT_MODULE_NAME).CarPlaySceneDelegate` |
| `project.yml` L84–87 | 同一角色配置（xcodegen info properties 生成源） |
| `CrateApp/CarPlay/CarPlaySceneDelegate.swift` L18 | `final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate`（T14 R2 落地） |

## 探测证据（逐项）

环境：Xcode 26.3（Build 17C529），iOS 26.2 runtime（23C54），macOS，CLI-only（无 GUI 交互）。

### 1. CarPlay 设备类型 —— 无

```
$ xcrun simctl list devicetypes | grep -i -A2 carplay   # 无输出，exit 1
$ ls /Library/Developer/CoreSimulator/Profiles/DeviceTypes/ | grep -i carplay   # 无输出
（121 个 .simdevicetype：iPhone/iPad/Watch/AppleTV/Vision，零 CarPlay）
```
**解读**：CoreSimulator 没有 CarPlay 设备类型，CarPlay 不是独立模拟器设备。

### 2. Runtime —— 无 CarPlay runtime

```
$ xcrun simctl list runtimes
iOS 26.2 (26.2 - 23C54) - com.apple.CoreSimulator.SimRuntime.iOS-26-2
```
**解读**：唯一 runtime 是 iOS；无 CarPlay 专属 runtime/component。

### 3. Xcode 安装内探测 —— 仅 SDK framework，无模拟器组件

```
$ find /Applications/Xcode.app -iname "*carplay*"
→ 只命中 SDK：iPhoneOS.sdk / iPhoneSimulator.sdk / MacOSX.sdk(iOSSupport) 的
  CarPlay.framework + swiftmodule + tbd；Toolchains prebuilt-modules。
  无任何 CarPlay 模拟器 app/插件/组件。
$ xcrun simctl help | grep -i carplay   # 无输出，exit 1
```
**解读**：与前期调查一致——本机无独立 CarPlay 模拟器组件；CarPlay.framework 只是编译期 SDK。

### 4. 动态注册探测（boot 专用 iPhone 17 Pro Max，UDID 6C1E2962）

> 注：iPhone 17 Pro / iPhone 17 当时被其他 agent 占用（Booted），只用 17 Pro Max 一台。

```
$ xcrun simctl boot 6C1E2962-...                      # OK
$ xcodebuild build -project Crate.xcodeproj -scheme CrateApp \
    -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max' \
    CODE_SIGNING_ALLOWED=NO                            # BUILD SUCCEEDED
$ xcrun simctl install 6C1E2962-... .../CrateApp.app  # OK
$ xcrun simctl launch 6C1E2962-... com.example.crate  # pid 88180
```

启动后 15–20 秒及后续数分钟内的探测：

| 探测 | 结果 |
|---|---|
| `simctl list devices`（含 booted） | **无** CarPlay 配对设备出现；只有 3 台 iPhone |
| 宿主机 `ps aux \| grep -i carplay` | 无进程 |
| 宿主机 `log show --predicate 'process == "CarPlaySimulator"'` | **空**（无此进程） |
| 宿主机 `log show` eventMessage CONTAINS "CarPlay" | 只有 bluetoothd BLE 扫描噪声（物理 iPhone 广播的服务位，无关）+ 另一 agent 的 xcodebuild 测试行 |
| 模拟器内 `launchctl list` | `com.apple.CarPlayApp`（**已注册，state=not running**）+ `com.apple.carkitd`（running，随 app 启动按需拉起） |
| CrateApp 日志 grep carplay/CPTemplate/sceneDidConnect | **零活动**（只有主场景 FrontBoard  realizes） |

### 5. 关键发现：runtime 内确实有完整的车机侧栈（但连不上手机侧）

模拟器 runtime 卷内存在（`/Library/Developer/CoreSimulator/Volumes/iOS_23C54/.../RuntimeRoot/`）：
- `System/Library/CoreServices/CarPlay.app`（车机头单元 app：68KB Mach-O + 4.8MB Assets.car + `BSServiceDomains` 含 `com.apple.CarPlayApp.session` 会话服务）
- `System/Library/CoreServices/CarPlayTemplateUIHost.app`
- `System/Library/LaunchDaemons/com.apple.CarPlayApp.plist`（POSIXSpawnType=App，UserName=mobile）
- PrivateFrameworks：CarKit / CarPlayUI / CarPlayServices / CarPlayUIServices / CarPlaySetup / CarPlaySupport / CarAccessoryFramework
- `System/Library/AccessibilityBundles/CarPlay.axbundle`

手动启动车机侧：

```
$ xcrun simctl spawn 6C1E2962-... launchctl kickstart -k user/501/com.apple.CarPlayApp
→ state = running（pid 88594，never exited）
```

CarPlay.app 日志显示它正常初始化：创建虚拟显示（`FBSDisplayConfiguration ... mode: "440x956@3x"`）、注册 8 个 XPC service、连接 CarKit 服务、BoardServices domain 初始化。

**但是**：CrateApp 侧日志在 CarPlay.app 启动后依然**零 CarPlay 活动**——车机侧没有与手机侧 app 建立会话连接。

### 6. 连接触发的根因：GUI/IDE 私有路径，无 CLI 入口

Simulator.app（宿主机，Xcode 内置）二进制内含：
```
enableCarPlay:error:
"Enabled CarPlay UI. CarPlay should be running."
"Error enabling CarPlay: %@"
showCarplayControls / CarPlayExtraOptions / CarPlayConfig / ext_display_carplay
carplayScreen(size:scale:carplayProperties:)
```
SimulatorKit.framework（私有）内含：
```
IndigoHIDMessageToCreateCarPlayService(BOOL) / IndigoHIDMessageToRemoveCarPlayService(void)
createScreenWithProperties:currentMode:pixelSize:carPlayProperties:...
```
**解读**：CarPlay 模拟器的启用 = Simulator.app 通过 HID 消息给模拟设备注入 CarPlay 服务 + 创建 CarPlay 屏幕。这条路径由 **Xcode GUI / IDE 调试会话**驱动；`simctl`、`xcodebuild` 均无对应 CLI 入口。Xcode 在调试带 CarPlay scene 的 app 时自动走这条路径（弹出 CarPlay 模拟器窗口）——这正是历史上"Xcode CarPlay Simulator"的机制。

补充：当时运行中的 Simulator.app（另一 agent 实例，pid 80811）宿主机日志中无任何 CarPlay 启用记录（`process == "Simulator" AND CONTAINS[c] "carplay"` → 空），即当前没有任何设备启用 CarPlay。

### 7. 不确定性声明（诚实）

- 未用截图验证 CarPlay.app 手动启动后是否真正渲染了头单元界面（任务禁止读图）；仅有日志证据（显示创建 + 服务注册）。此不确定性**不影响裁决**：即使能渲染，CLI 也无法触发它与手机侧 app 的连接（第 5/6 条已实证）。
- 「Xcode GUI 调试 CarPlay app 时自动弹 CarPlay 模拟器」基于 Simulator.app 内嵌 API/日志字符串 + 历史机制推断，本次 spike 未实际打开 Xcode GUI 验证（CLI-only 环境，且避免干扰其他 agent 的模拟器会话）。
- CarPlay audio entitlement 尚未获批（owner handoff 项）；GUI 路径下 CarPlay 连接是否完全可用，待 owner 侧确认（README 既有口径：获批前 CarPlay 仅模拟器验证）。

## 覆盖边界：自动化层已覆盖 vs 硬件日缺口

**已覆盖（单测，逻辑层，零人工）**：
- `CarPlayTemplates.root(...)` 模板构建：两 tab、`assistantCellConfiguration`（.top/.always/.playMedia）字段与接线 —— `Tests/PlaybackEnhancementsTests.swift` L132–152
- CarPlay scene 连接预取接线契约 —— `Tests/CarPlaySceneDelegateTests.swift`（SDK 无公开 init 的实证口径）
- 爱 toggle / RCC 命令状态同步逻辑（`PlayerCoordinator.toggleLove` 等）

**缺口（归硬件日，UI/系统层）**：
- 真头单元渲染与模板导航点按（列表 push、tab 切换、cell 选中起播）
- 无线 CarPlay 连接握手 + 连接即预取时序（MANUAL_VERIFICATION「CarPlay 连接期间逐出→自动重下」Review Focus #1）
- 嘿 Siri 语音链路（语音播放起播）
- 真车行为（断连/重连恢复等）

以上缺口**已全部在 `docs/MANUAL_VERIFICATION.md` CarPlay 矩阵内**（L14–24 等），硬件日本来就覆盖，无需新增自动化任务。

## 硬件日怎么测（owner 操作口径）

1. owner 带笔记本 + 真车（或至少真 iPhone + Xcode GUI）。
2. Xcode 设好 Development Team + CarPlay audio entitlement（获批后），真机运行 CrateApp → 上车自动连接 → 按 MANUAL_VERIFICATION.md CarPlay 节逐项勾选。
3. **可选中间手段**（不依赖车，仍属手动）：Xcode GUI 调试 CarPlay scene app 时，Xcode 自动启用 CarPlay 模拟器窗口（机制见第 6 条），可无车视觉验证模板 UI；此路径需 GUI，**不进零人工自动化系统**，仅作为硬件日之前的预演选项。

## 对后续任务的影响

- 自动化测试系统（本计划 Task 5–10）**不为 CarPlay UI 新增模拟器层测试任务**；CarPlay 逻辑层测试维持现状（已覆盖）。
- 设计文档 D5 的「能跑 → 补任务」分支不成立；「不能 → 归硬件日」分支成立。
- Task 10 报告中 CarPlay 覆盖口径：逻辑层单测 ✅ + UI/系统层归硬件日（MANUAL_VERIFICATION.md 矩阵）。