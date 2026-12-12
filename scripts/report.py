#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
report.py — Crate 自动化测试报告生成器（自动化测试系统 Task 10）

用法:
    python3 scripts/report.py [LOG_DIR]
      LOG_DIR  harness 运行目录（含 summary.json）；缺省 = build/test-logs/latest
    harness 契约调用: python3 scripts/report.py <LOG_DIR>（run-tests.sh Step 9）

输出:
    docs/TEST_REPORT.md（gitignored，由 harness 再生，勿手工提交）
      ① 总览（单测/UI 计数 + 门禁 + overall + device UDID）
      ② 矩阵覆盖映射表（docs/MANUAL_VERIFICATION.md 每条 → ✅ 自动 / ⏳ 原因）
      ③ 诚实标注节（导入选择器缺口 + CarPlay UI 硬件日裁决）

解析契约（Task 9 review 传递）:
  - 步骤成败以 summary.json 的 status 为权威（Step 5 容忍失败时 status=PASS
    但 exit_code 可能非零——不得拿 exit_code 反推）。
  - 计数一律取 summary.json 的 counts；不重 parse 原始 xcodebuild 日志
    （harness parse_counts 有单 bundle「取最后 Executed 行」假设，勿重复）。
  - counts.ui_tests 无 baseline_min 字段（设计如此）；unit_tests 有。
  - 门禁 ips 检查是全局的（不按设备过滤）——总览显示 device UDID 供排障。

纯标准库，零第三方依赖（项目红线）。
"""

import json
import sys
from datetime import datetime
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_PATH = REPO_ROOT / "docs" / "TEST_REPORT.md"

# ----------------------------------------------------------------------------
# 矩阵覆盖映射表（硬编码；每条 ✅ 都有据——测试名均逐条对照过测试代码断言）
#
# 编制依据：docs/MANUAL_VERIFICATION.md（10 条主矩阵 + 3 条 T17 追加）
# × Tests/（23 单测类 111 方法）+ UITests/（4 文件 10 用例）清单。
#
# 结论：13 条全部 ⏳——矩阵本体即 owner 真机条目（真车 CarPlay / 真 iCloud /
# 真机系统 UI），无任何一条能被模拟器自动化全量替代；自动化只覆盖其下的
# 逻辑层，故每条给「逻辑层自动化证据」注记（引用测试名，均可在代码中定位）。
# Review Focus #5 红线：禁无据 ✅ → 本表 0 条 ✅，注记逐条核实过断言。
# ----------------------------------------------------------------------------
MATRIX_SECTIONS = [
    (
        "验证条目（plan Step 3 verbatim，R3 收录）",
        [
            {
                "item": "首次启动全流程（含未登录 iCloud 引导——Review Focus #5）",
                "verdict": "⏳ 手动",
                "reason": "首启全流程需真机逐条勾选（矩阵执行方式）；「未登录 iCloud 引导」UI 本身无自动化断言",
                "evidence": "SmokeUITests.test_appLaunches_a11yQueryable（启动/主窗口/a11y 树）；"
                            "SeedUITests.test_seedMakesTracksAppear（-UITestSeed 门禁绕过钩子生效 = 门禁逻辑存在的证据）",
            },
            {
                "item": "Mac Finder 拖 DAW 工程文件夹 → iPhone 自动出现为专辑（含 cover.jpg 识别）",
                "verdict": "⏳ 硬件日",
                "reason": "「自动出现」依赖真 iCloud 跨设备同步（Finder 拖入 = ubiquity 落地）",
                "evidence": "cover.jpg 识别 = IndexerTests.test_coverJpgFallbackWhenNoEmbeddedCover（无内嵌封面 → coverArtData == cover.jpg 字节）；"
                            "iCloud 文件状态分类 = LocalStateTrackerTests.test_classify_ubiquitousDownloaded_isOnDevice / "
                            "test_classify_ubiquitousCloudPlaceholder_isOnDemand；索引生成 = IndexerTests.test_firstIndexCreatesTracks",
            },
            {
                "item": "AirDrop / Share Extension / App 内导入三条路径各走一遍",
                "verdict": "⏳ 手动",
                "reason": "三条路径均经系统 UI（AirDrop 面板 / Share 面板 / fileImporter 系统选择器），XCUITest 不可自动化"
                          "——App 内导入 = 单测 ImportServiceTests 覆盖 + 手动矩阵项（计划 Review Focus #4 裁决，不假称 UI 覆盖）",
                "evidence": "导入逻辑 = ImportServiceTests×5（test_importReportsPerFileProgress 进度 / "
                            "test_importLargeFileProgressAndIntegrity 128MB 完整性 / test_importPreservesFolderStructure 等）；"
                            "ShareExt 交接队列 = PendingImportsTests.test_addThenTakeAllMovesFile / test_takeAllEmptyReturnsEmpty",
            },
            {
                "item": "Review Focus #2：Mac 删掉队列中的文件 → 「缺失」状态可见、播放干净跳过不崩溃",
                "verdict": "⏳ 硬件日",
                "reason": "端到端需真 iCloud（Mac 删文件 → iPhone 可见缺失）；逻辑层已全量钉死",
                "evidence": "缺失标记 = IndexerTests.test_vanishedFileMarkedMissingNotDeleted + ReconcilerTests.test_vanishedFileProducesMarkMissing；"
                            "错误绝不静默不崩溃 = PlayerCoordinatorTests.test_trackMissingSurfacesError（onError 必调 + 不 play + stop 语义）+ "
                            "TrackDeleterTests.test_deleteTrackWithMissingFile_recordOnlyNoCrash + "
                            "LocalStateTrackerTests.test_state_forMissingURL_returnsMissingNeverThrows；"
                            "分析链跳过缺失 = ReplayGainAnalyzerTests.test_queueMissingSkipsMissingFile",
            },
            {
                "item": "Review Focus #3：慢网导入大 WAV，进度可见、其他操作不阻塞",
                "verdict": "⏳ 硬件日",
                "reason": "「慢网」为真实网络条件，模拟器不可复现；进度回调逻辑已单测钉死",
                "evidence": "ImportServiceTests.test_importLargeFileProgressAndIntegrity（128MB WAV 进度事件 + 完整性）+ "
                            "test_importReportsPerFileProgress（逐文件进度 + 白名单 total 计数）",
            },
            {
                "item": "无线 CarPlay 上车自动连接 → 预取发生（下载指示）、不起播；手动点歌即播",
                "verdict": "⏳ 硬件日",
                "reason": "真车 CarPlay 连接归硬件日（Task 4 spike 裁决：simctl 无 CarPlay 入口，模拟器层不可自动化）；"
                          "预取选择/不起播/快路径逻辑已单测钉死",
                "evidence": "预取选择 = PrefetchSelectionTests×5（test_selectsFirstNonLocalInOrder 等）+ "
                            "CarPlaySceneDelegateTests.test_carConnectLimitPinned（连接预取数 = 5）；"
                            "在设备快路径即播 = PlayerCoordinatorTests.test_onDeviceFastPathPlaysImmediately；"
                            "队列推进顺序消费语义 = QueueOpsTests.test_advance_sequentialConsumesUpNext"
                            "（「只预取不起播」接线契约见 Review Focus #4 条：CarPlaySceneDelegateTests.test_didConnectWiringSourceContract）",
            },
            {
                "item": "Review Focus #4：播放中无线断开/重连 → 继续或干净恢复、不重复起播",
                "verdict": "⏳ 硬件日",
                "reason": "真车无线断连/重连场景；队列状态恢复与连接接线契约已单测钉死",
                "evidence": "队列状态恢复 = PlayerCoordinatorTests.test_queueStateRestoredOnRelaunch；"
                            "连接接线契约 = CarPlaySceneDelegateTests.test_didConnectWiringSourceContract",
            },
            {
                "item": "Review Focus #1：CarPlay 连接期间触发逐出 → 自动重下、切歌不卡死",
                "verdict": "⏳ 硬件日",
                "reason": "逐出 = 真 iCloud ubiquity 行为（模拟器无法触发真实逐出）；逐出态分类/预取/队列推进已单测钉死",
                "evidence": "逐出态分类 = LocalStateTrackerTests.test_classify_ubiquitousCloudPlaceholder_isOnDemand；"
                            "非本地曲目预取 = PrefetchSelectionTests.test_selectsFirstNonLocalInOrder；"
                            "切歌推进 = PlayerCoordinatorTests.test_itemFinishedAdvancesQueue",
            },
            {
                "item": "锁屏/控制中心/Siri 三通道控制一致",
                "verdict": "⏳ 手动",
                "reason": "锁屏/控制中心为系统 UI，不可自动化；「一致」需真机三通道对照。"
                          "Siri 意图映射与控制动作逻辑已单测钉死",
                "evidence": "Siri 意图 = SiriIntentsTests.test_mediaItemMappingFromTrack / test_searchTracksMapsMatches；"
                            "控制动作 = PlayerCoordinatorTests.test_togglePlayPauseResumesAtPausedPosition / "
                            "test_skipForwardAdvances / test_skipBackwardRestartsCurrent",
            },
            {
                "item": "iCloud 空间不足报错路径",
                "verdict": "⏳ 硬件日",
                "reason": "需真 iCloud 空间不足状态（无法在模拟器构造）；无单测覆盖（诚实标注，不假称）",
                "evidence": "—（无自动化覆盖）",
            },
        ],
    ),
    (
        "T17 追加条目（借鉴三件套，owner 真机验证）",
        [
            {
                "item": "播放中拔耳机/蓝牙 → 音乐自动暂停（不从外放轰出）；中断（来电/Siri 抢占）结束后自动续播；"
                        "[可选] 插回 → 自动续播（v1 默认不做）",
                "verdict": "⏳ 硬件日",
                "reason": "真实路由变更/系统中断需真机触发；决策逻辑（暂停判定 + 中断意图记录/消费）已单测全量钉死",
                "evidence": "PlaybackEnhancementsTests.test_shouldPauseOnRouteChange_headphonesUnplugged / "
                            "test_shouldPauseOnRouteChange_bluetoothUnplugged / test_shouldPauseOnRouteChange_noPauseWhenNotUnplugged；"
                            "test_interruptionIntent_recordOnBeganConsumeOnEnded（began→暂停+记录、ended→续播、不双重续播、用户暂停不记录）",
            },
            {
                "item": "锁屏/控制中心「正在播放」卡片「爱」按钮 → toggle lovedAt，状态与 App 内 TrackRow 同步（≤1s）",
                "verdict": "⏳ 手动",
                "reason": "锁屏/控制中心卡片为系统 UI 不可自动化；love toggle 持久化与 App 内 Now Playing→TrackRow 同步已自动化覆盖",
                "evidence": "PlaybackEnhancementsTests.test_toggleLove_nilToSetAndBackPersisted（lovedAt nil→set→nil + 持久化）；"
                            "PlaybackJourneyTests.test_loveToggle_reflectsState（App 内行菜单 toggle → 文案翻转）+ "
                            "test_playPause_loveFromNowPlaying（Now Playing 路径 love）",
            },
            {
                "item": "CarPlay 歌单/浏览列表顶部「嘿 Siri」入口 → 点按起 Siri 语音播放",
                "verdict": "⏳ 硬件日",
                "reason": "CarPlay UI + 真 Siri 语音归硬件日（已知限制 #6：模拟器仅 launch 门禁）；"
                          "assistant cell 接线与 Siri 意图映射已单测钉死",
                "evidence": "PlaybackEnhancementsTests.test_rootTemplates_haveAssistantCellConfiguration"
                            "（root 模板两 tab 均接线 assistant cell：top/always/playMedia）+ "
                            "test_assistantCellConfiguration_fields；SiriIntentsTests.test_mediaItemMappingFromTrack",
            },
        ],
    ),
]

# ----------------------------------------------------------------------------


def find_step(summary, step_id):
    for step in summary.get("steps", []):
        if str(step.get("id", "")) == step_id:
            return step
    return None


def fmt_count(entry):
    if not entry:
        return "未解析（以步骤 status 为准）"
    return f"{entry.get('executed', '?')} executed / {entry.get('failed', '?')} failed"


def build_report(summary: dict, log_dir: Path) -> str:
    lines = []
    add = lines.append

    run_id = summary.get("run_id", "?")
    device = summary.get("device", "?")
    udid = summary.get("udid", "?")
    overall = summary.get("overall", "?")
    exit_code = summary.get("exit_code", "?")

    add("# Crate 自动化测试报告（TEST_REPORT）")
    add("")
    add(f"> 生成时间：{datetime.now().strftime('%Y-%m-%d %H:%M:%S')} · "
        f"来源运行：`build/test-logs/{run_id}/`")
    add("")

    # ---- ① 总览 ----
    add("## ① 总览")
    add("")
    add(f"| 项 | 值 |")
    add(f"|----|----|")
    add(f"| overall / exit_code | **{overall}** / {exit_code} |")
    add(f"| 设备 | {device}（`{udid}`） |")
    add(f"| 单测（CrateTests） | {fmt_count(summary.get('counts', {}).get('unit_tests'))} |")
    unit = summary.get("counts", {}).get("unit_tests")
    if unit and unit.get("baseline_min") is not None:
        executed = unit.get("executed", 0)
        baseline = unit["baseline_min"]
        mark = "✓ 达标" if executed >= baseline else "✗ 低于基线（测试丢失？）"
        add(f"| 单测基线 | executed ≥ {baseline}：{mark} |")
    add(f"| UI 测试（CrateUITests） | {fmt_count(summary.get('counts', {}).get('ui_tests'))} |")
    gate = find_step(summary, "08")
    gate_status = gate["status"] if gate else "未找到"
    add(f"| 启动门禁（install/launch/PID/崩溃 ips） | {gate_status} |")
    add("")
    add("> 注：门禁崩溃 ips 检查为**全局**（`~/Library/Logs/DiagnosticReports` 不按设备过滤）；"
        "多设备并行排障时以本表 device UDID 区分运行归属。")
    add("")
    add("### 步骤状态（以 summary.json `status` 为权威）")
    add("")
    add("| # | 步骤 | status | 耗时 | 注记 |")
    add("|---|------|--------|------|------|")
    for step in summary.get("steps", []):
        note = step.get("notes", "") or ""
        add(f"| {step.get('id')} | {step.get('name')} | {step.get('status')} | "
            f"{step.get('duration_s', 0)}s | {note} |")
    add("")

    # ---- ② 矩阵覆盖映射表 ----
    add("## ② 矩阵覆盖映射（docs/MANUAL_VERIFICATION.md 逐条）")
    add("")
    n_total = sum(len(items) for _, items in MATRIX_SECTIONS)
    n_auto = sum(1 for _, items in MATRIX_SECTIONS for it in items if it["verdict"].startswith("✅"))
    n_hw = sum(1 for _, items in MATRIX_SECTIONS for it in items if it["verdict"] == "⏳ 硬件日")
    n_manual = n_total - n_auto - n_hw
    add(f"**统计**：共 {n_total} 条 = ✅ 自动 {n_auto} / ⏳ 硬件日 {n_hw} / ⏳ 手动 {n_manual}。")
    add("")
    add("**显式映射原则（Review Focus #5）**：✅ 必须有据——所引测试真实存在且断言覆盖该项；"
        "拿不准一律 ⏳。本矩阵本体 = owner 真机条目（真车 CarPlay / 真 iCloud / 真机系统 UI），"
        "故 **0 条可全量自动化**；每条注记其「逻辑层自动化证据」（均可在 Tests/UITests 代码中定位断言）。")
    add("")
    for section_title, items in MATRIX_SECTIONS:
        add(f"### {section_title}")
        add("")
        add("| 验证条目 | 判定 | 原因 | 逻辑层自动化证据 |")
        add("|----------|------|------|------------------|")
        for it in items:
            add(f"| {it['item']} | {it['verdict']} | {it['reason']} | {it['evidence']} |")
        add("")

    # ---- ③ 诚实标注节 ----
    add("## ③ 诚实标注")
    add("")
    add("1. **导入选择器缺口**：App 内导入经 `fileImporter` 系统选择器（XCUITest 不可自动化）——"
        "该路径标注「单测 ImportServiceTests 覆盖 + 手动矩阵项」，不假称 UI 覆盖（计划 Review Focus #4 裁决）。")
    add("2. **CarPlay UI 硬件日裁决（Task 4 spike）**：simctl 无 CarPlay 设备类型/子命令，连接触发 = "
        "Simulator.app 私有 `enableCarPlay:` + HID 消息（仅 GUI/IDE 驱动），XCUITest 辅助树覆盖不到头单元窗口"
        "→ CarPlay UI 归硬件日（详见 docs/superpowers/specs/2026-12-11-carplay-simulator-spike.md）。")
    add("3. **v0.1 tag gate**：本矩阵全部条目勾完（owner 侧动作）后才打 `v0.1` tag；本报告 0 条 ✅ "
        "不代表可跳过矩阵——模拟器层绿 = 逻辑层回归通过，硬件日条目仍需真机逐条执行。")
    add("")

    # ---- 尾部 ----
    add("---")
    add("")
    add(f"*本文件由 `scripts/report.py` 生成（来源 `{log_dir}/summary.json`），**gitignored，由 harness "
        f"（`bash scripts/run-tests.sh`）再生，勿手工提交**。生成时间："
        f"{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}。*")
    add("")
    return "\n".join(lines)


def main() -> int:
    if len(sys.argv) > 1:
        log_dir = Path(sys.argv[1]).resolve()
    else:
        log_dir = (REPO_ROOT / "build" / "test-logs" / "latest").resolve()

    summary_path = log_dir / "summary.json"
    if not summary_path.is_file():
        print(f"report.py: 找不到 {summary_path}（先跑 bash scripts/run-tests.sh）", file=sys.stderr)
        return 1
    try:
        summary = json.loads(summary_path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError) as exc:
        print(f"report.py: summary.json 解析失败：{exc}", file=sys.stderr)
        return 1

    report = build_report(summary, log_dir)
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    OUT_PATH.write_text(report, encoding="utf-8")
    print(f"report.py: 报告已生成 → {OUT_PATH.relative_to(REPO_ROOT)}（来源 {log_dir.name}）")
    return 0


if __name__ == "__main__":
    sys.exit(main())