#!/usr/bin/env bash
# ============================================================================
# run-tests.sh — Crate 一键测试 harness（自动化测试系统 Task 9）
#
# 用途：单命令编排全链路验证，顺序 =
#   xcodegen → fixtures → 双构建 → 全量单测 → 容器重置 → UI 测试 → 启动门禁 → report.py
#   每步完整输出 tee 到 build/test-logs/<时间戳>/<步骤>.log；失败步骤不静默：
#   收集完所有步骤（依赖跳过也记录）后统一非零退出，结尾摘要列出失败步骤。
#   退出码：0 = 全绿（含非阻塞跳过）；1 = 有失败/依赖跳过步骤；2 = 预检失败。
#
# 两层测试模型：
#   - 模拟器层（本脚本）：零人工。全量单测 + UI 旅程测试 + 启动门禁，日常回归用。
#   - 硬件日层（owner）：真车 CarPlay / 真机 / 真 iCloud / Review Focus 矩阵，
#     不在本脚本范围（见 docs/MANUAL_VERIFICATION.md）。
#
# fixtures 隐私：TestFixtures/ 全部由 scripts/make-fixtures.sh 从合成源
#   （ffmpeg lavfi sine）生成，不依赖也不包含 owner 真实样本；真实样本只经
#   环境变量 CRATE_REAL_SAMPLES_DIR 指向本机路径，永不入库。
#
# 设备参数化（单运行锁：同时只允许一个实例；多设备 = 串行切换 UDID）：
#   位置参数 $1 > 环境变量 CRATE_TEST_UDID > 默认 iPhone 17 Pro
#   （5D15D6E6-CB3E-42CD-87C8-B5F400E06721）。
#   ⚠️ 不要指向他人正在用的设备（如 iPhone 17 = 711821B4，Task 8 占用）。
#   锁：build/test-logs/.run-tests.lock（持有 PID 已死的陈旧锁自动接管）。
#
# 日志布局（Task 10 report.py 解析契约）：
#   build/test-logs/<YYYYmmdd-HHMMSS>/
#     01-xcodegen.log … 09-report.log    每步完整输出（含重试分隔符）
#     summary.json                       机读摘要（两阶段写入，含 "phase" 字段）：
#                                        preliminary = Step 9 之前（步骤 1–8 真实状态 +
#                                        Step 9=PENDING；report.py 在 Step 9 消费此版）；
#                                        final = Step 9 之后（全 9 步真实状态 + overall/exit_code）
#     summary-preliminary.json           preliminary 留痕副本（summary.json 被 final 覆盖后仍可审计）
#     summary.txt                        人读摘要（仅反映最终版；report.py 不消费）
#     .run-start                         启动门禁崩溃 ips 新旧对比基准
#   build/test-logs/latest               → 最近一次运行目录（symlink）
#   构建产物独立目录 build/harness-DerivedData/（避免与并行 xcodebuild 撞锁；
#   门禁 .app 路径 = <该目录>/Build/Products/Debug-iphonesimulator/CrateApp.app）
#
# 容器重置（controller 裁决 A，Task 8 隔离缺口）：UI 阶段跑前
#   `xcrun simctl uninstall <UDID> com.example.crate` 重置跨运行污染；
#   失败容忍（app 可能本来就没装），卸载后 UI 测试自动重装重播种。
#   套件内顺序污染由 seed 钩子负责，harness 只管跨运行。
#
# 构建撞锁重试：xcodebuild 步骤（03/04/06/07）失败且日志含并发特征
#   （another instance / already running / is busy / .lock 等）→ 等 45s 重试，
#   最多 3 次重试；非锁特征失败立即判定，不浪费时间。
#
# 用法：bash scripts/run-tests.sh [UDID]
# ============================================================================
set -u -o pipefail

# ----------------------------------------------------------------------------
# 配置
# ----------------------------------------------------------------------------
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

DEFAULT_UDID="5D15D6E6-CB3E-42CD-87C8-B5F400E06721"  # iPhone 17 Pro
UDID="${1:-${CRATE_TEST_UDID:-$DEFAULT_UDID}}"
BUNDLE_ID="com.example.crate"
PROJECT="Crate.xcodeproj"
DERIVED="$REPO_ROOT/build/harness-DerivedData"
APP="$DERIVED/Build/Products/Debug-iphonesimulator/CrateApp.app"
LOG_ROOT="$REPO_ROOT/build/test-logs"
RUN_ID="$(date +%Y%m%d-%H%M%S)"
LOG_DIR="$LOG_ROOT/$RUN_ID"
MIN_UNIT_TESTS=106   # Task 1 全量基线；只断言 ≥，不硬编码 ==（后续任务会新增）
MIN_UI_TESTS=10      # UI 基线（Fix round C，V4）：只断言 ≥——测试文件丢失导致计数回退 → 红
ATTEMPTS_MAX=4       # 撞锁重试：1 次初始 + 最多 3 次重试
RETRY_WAIT=45        # 30–60s 取中值

# ----------------------------------------------------------------------------
# 单运行锁（Fix round A，A1–A4）：同一时刻只允许一个 run-tests.sh 实例。
# RUN_ID 秒级 + 共享 DERIVED / TestFixtures / DiagnosticReports——并行运行会
# 互撞 LOG_DIR / 构建 / 重签名 / 崩溃归因（见全分支终审 A1–A4）。
# 多设备 = 串行切换 UDID。陈旧锁（持有 PID 已死）自动接管。
# ----------------------------------------------------------------------------
LOCK_DIR="$LOG_ROOT/.run-tests.lock"
mkdir -p "$LOG_ROOT"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  LOCK_PID="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
  if [ -n "$LOCK_PID" ] && ! kill -0 "$LOCK_PID" 2>/dev/null; then
    echo "[lock] 发现陈旧锁（PID $LOCK_PID 已不存在）——接管" >&2
    rm -rf "$LOCK_DIR"
    mkdir "$LOCK_DIR" 2>/dev/null || { echo "[lock] 锁竞争，放弃启动" >&2; exit 1; }
  else
    echo "[lock] 已有测试运行在进行（PID ${LOCK_PID:-未知}，锁目录：$LOCK_DIR）" >&2
    echo "       拒绝并行启动；如确认无运行在跑，删除锁目录后重试：rm -rf '$LOCK_DIR'" >&2
    exit 1
  fi
fi
echo $$ > "$LOCK_DIR/pid"
trap 'rm -rf "$LOCK_DIR"' EXIT

mkdir -p "$LOG_DIR"
touch "$LOG_DIR/.run-start"
ln -sfn "$LOG_DIR" "$LOG_ROOT/latest" 2>/dev/null || true

# ----------------------------------------------------------------------------
# 步骤簿记（bash 3.2 兼容：并行索引数组，不用关联数组）
# ----------------------------------------------------------------------------
STEP_NAME[1]="xcodegen generate"
STEP_NAME[2]="fixtures (make-fixtures.sh)"
STEP_NAME[3]="build CrateApp"
STEP_NAME[4]="build-for-testing CrateUITests"
STEP_NAME[5]="reset container (simctl uninstall)"
STEP_NAME[6]="unit tests (CrateTests)"
STEP_NAME[7]="UI tests (CrateUITests)"
STEP_NAME[8]="launch gate (install/launch/PID/crash)"
STEP_NAME[9]="report.py"
STEP_STATUS[1]="PENDING"; STEP_STATUS[2]="PENDING"; STEP_STATUS[3]="PENDING"
STEP_STATUS[4]="PENDING"; STEP_STATUS[5]="PENDING"; STEP_STATUS[6]="PENDING"
STEP_STATUS[7]="PENDING"; STEP_STATUS[8]="PENDING"; STEP_STATUS[9]="PENDING"
STEP_RC[1]=""; STEP_RC[2]=""; STEP_RC[3]=""; STEP_RC[4]=""; STEP_RC[5]=""; STEP_RC[6]=""
STEP_RC[7]=""; STEP_RC[8]=""; STEP_RC[9]=""
STEP_DUR[1]=""; STEP_DUR[2]=""; STEP_DUR[3]=""; STEP_DUR[4]=""; STEP_DUR[5]=""
STEP_DUR[6]=""; STEP_DUR[7]=""; STEP_DUR[8]=""; STEP_DUR[9]=""
STEP_NOTE[1]=""; STEP_NOTE[2]=""; STEP_NOTE[3]=""; STEP_NOTE[4]=""; STEP_NOTE[5]=""
STEP_NOTE[6]=""; STEP_NOTE[7]=""; STEP_NOTE[8]=""; STEP_NOTE[9]=""
STEP_BLOCKING[1]="yes"; STEP_BLOCKING[2]="yes"; STEP_BLOCKING[3]="yes"
STEP_BLOCKING[4]="yes"; STEP_BLOCKING[5]="yes"; STEP_BLOCKING[6]="yes"
STEP_BLOCKING[7]="yes"; STEP_BLOCKING[8]="yes"; STEP_BLOCKING[9]="yes"

UNIT_COUNTED=""   # "executed failed" 或空
UI_COUNTED=""

# mark <idx> <status> <rc> <dur_s> <note>
mark() {
  STEP_STATUS[$1]="$2"
  STEP_RC[$1]="$3"
  STEP_DUR[$1]="$4"
  STEP_NOTE[$1]="$(printf '%s' "$5" | tr -d '"\n')"
  printf '[%s] %s (%ss) rc=%s %s\n' \
    "$2" "${STEP_NAME[$1]}" "$4" "$3" "${STEP_NOTE[$1]:+→ ${STEP_NOTE[$1]}}"
}

# 步骤日志文件名（与各处 tee 目标一一对应；Task 10 按此名解析）
LOGFILE[1]="01-xcodegen.log"
LOGFILE[2]="02-fixtures.log"
LOGFILE[3]="03-build-app.log"
LOGFILE[4]="04-build-uitests.log"
LOGFILE[5]="05-reset-container.log"
LOGFILE[6]="06-unit-tests.log"
LOGFILE[7]="07-ui-tests.log"
LOGFILE[8]="08-launch-gate.log"
LOGFILE[9]="09-report.log"

# ----------------------------------------------------------------------------
# 预检
# ----------------------------------------------------------------------------
XCODEGEN="$(command -v xcodegen 2>/dev/null || true)"
[ -z "$XCODEGEN" ] && [ -x /opt/homebrew/bin/xcodegen ] && XCODEGEN=/opt/homebrew/bin/xcodegen
FFMPEG="$(command -v ffmpeg 2>/dev/null || true)"

if [ -z "$XCODEGEN" ]; then
  echo "预检失败：找不到 xcodegen（PATH 或 /opt/homebrew/bin）" >&2
  exit 2
fi
if [ -z "$FFMPEG" ]; then
  echo "预检失败：找不到 ffmpeg（fixtures 生成依赖）" >&2
  exit 2
fi
if ! xcrun simctl list devices 2>/dev/null | grep -Fq "($UDID)"; then
  echo "预检失败：UDID $UDID 不在模拟器设备列表（xcrun simctl list devices）" >&2
  exit 2
fi
DEVICE_NAME="$(xcrun simctl list devices 2>/dev/null | grep -F "($UDID)" | head -n 1 \
  | sed -E 's/^[[:space:]]*([^()]+)[[:space:]]+\(.*/\1/')"

printf '==== run-tests.sh 启动 ====\n'
printf '仓库: %s\n设备: %s (%s)\n日志: %s\n\n' \
  "$REPO_ROOT" "$DEVICE_NAME" "$UDID" "$LOG_DIR"

# ----------------------------------------------------------------------------
# 工具函数
# ----------------------------------------------------------------------------
# is_contention <logfile>：失败是否疑似并行构建撞锁
is_contention() {
  grep -Eqi 'another instance|already running|is busy|\.lock|DeviceIsBusy' "$1"
}

# run_cmd_retry <logfile> <cmd...>
# 执行命令，输出 tee 到日志（首次覆盖、重试追加）；撞锁 → 等 RETRY_WAIT 重试。
# 返回命令退出码。
run_cmd_retry() {
  local logfile="$1"; shift
  local attempt=1 rc=0
  while :; do
    if [ "$attempt" -gt 1 ]; then
      printf '\n=== 重试 attempt %d/%d（等 %ds，疑似并行构建撞锁）===\n' \
        "$attempt" "$ATTEMPTS_MAX" "$RETRY_WAIT" >> "$logfile"
    fi
    if [ "$attempt" -eq 1 ]; then
      "$@" 2>&1 | tee "$logfile"; rc=${PIPESTATUS[0]}
    else
      "$@" 2>&1 | tee -a "$logfile"; rc=${PIPESTATUS[0]}
    fi
    if [ "$rc" -eq 0 ]; then
      return 0
    fi
    if [ "$attempt" -ge "$ATTEMPTS_MAX" ] || ! is_contention "$logfile"; then
      return "$rc"
    fi
    printf '[retry] 步骤失败且日志含并发特征；等待 %ds 后重试（%d/%d）...\n' \
      "$RETRY_WAIT" "$((attempt))" "$((ATTEMPTS_MAX - 1))"
    sleep "$RETRY_WAIT"
    attempt=$((attempt + 1))
  done
}

# parse_counts <logfile>：stdout "executed failed"；无匹配则非零返回
parse_counts() {
  local line
  line=$(grep -E 'Executed [0-9]+ tests?, with [0-9]+ failures?' "$1" | tail -n 1)
  [ -z "$line" ] && return 1
  printf '%s' "$line" | sed -E 's/.*Executed ([0-9]+) tests?, with ([0-9]+) failures?.*/\1 \2/'
}

# skip_step <idx> <note>：前置失败依赖跳过（阻塞 overall）
skip_step() {
  local t0 t1
  t0=$(date +%s)
  mark "$1" "SKIP" "" "0" "前置失败：$2"
  STEP_RC[$1]="skipped"
  t1=$(date +%s)
  STEP_DUR[$1]="0"
}

# compute_overall <max_idx>：1..max 内有 FAIL 或阻塞 SKIP → 输出 1，否则 0
compute_overall() {
  local max="$1" i bad=0 st
  for i in $(seq 1 "$max"); do
    st="${STEP_STATUS[$i]}"
    if [ "$st" = "FAIL" ]; then bad=1; fi
    if [ "$st" = "SKIP" ] && [ "${STEP_BLOCKING[$i]}" = "yes" ]; then bad=1; fi
  done
  printf '%d' "$bad"
}

# write_summary_json <preliminary|final>：两阶段写 $LOG_DIR/summary.json
#   preliminary（Step 9 之前调用）：步骤 1–8 真实状态；Step 9 = 数组现值 PENDING。
#     1–8 全绿 → overall="pending" 且省略 exit_code（最终退出码未定；report.py
#     对二者均容忍：status 只渲染不分支，exit_code 缺失渲染 "?"——已核实零改动兼容）。
#     1–8 已有 FAIL/阻塞 SKIP → overall="FAIL" + exit_code=1（最终值已定，Step 9 不改变）。
#   final（Step 9 之后调用，无条件执行——线性流程无提前 exit 路径）：全 9 步真实状态 + overall/exit_code。
write_summary_json() {
  local phase="$1" bad overall_json
  bad="$(compute_overall 9)"
  if [ "$bad" -eq 1 ]; then
    overall_json="FAIL"
  elif [ "$phase" = "preliminary" ]; then
    overall_json="pending"
  else
    overall_json="PASS"
  fi
  {
    printf '{\n'
    printf '  "run_id": "%s",\n' "$RUN_ID"
    printf '  "phase": "%s",\n' "$phase"
    printf '  "log_dir": "build/test-logs/%s",\n' "$RUN_ID"
    printf '  "repo": "%s",\n' "$REPO_ROOT"
    printf '  "udid": "%s",\n' "$UDID"
    printf '  "device": "%s",\n' "$DEVICE_NAME"
    printf '  "bundle_id": "%s",\n' "$BUNDLE_ID"
    if [ "$bad" -eq 1 ]; then
      printf '  "exit_code": 1,\n'
    elif [ "$phase" = "final" ]; then
      printf '  "exit_code": 0,\n'
    fi
    # preliminary + 1–8 全绿：省略 exit_code 键（report.py → "?"）
    printf '  "overall": "%s",\n' "$overall_json"
    printf '  "counts": {\n'
    if [ -n "$UNIT_COUNTED" ]; then
      printf '    "unit_tests": {"executed": %s, "failed": %s, "baseline_min": %d},\n' \
        "${UNIT_COUNTED%% *}" "${UNIT_COUNTED##* }" "$MIN_UNIT_TESTS"
    else
      printf '    "unit_tests": null,\n'
    fi
    if [ -n "$UI_COUNTED" ]; then
      printf '    "ui_tests": {"executed": %s, "failed": %s}\n' "${UI_COUNTED%% *}" "${UI_COUNTED##* }"
    else
      printf '    "ui_tests": null\n'
    fi
    printf '  },\n'
    printf '  "steps": [\n'
    for i in 1 2 3 4 5 6 7 8 9; do
      rc_val="${STEP_RC[$i]:-}"
      case "$rc_val" in (''|*[!0-9]*) rc_json="null";; *) rc_json="$rc_val";; esac
      printf '    {"id": "%02d", "name": "%s", "status": "%s", "exit_code": %s, "duration_s": %s, "log": "%s", "blocking": "%s", "notes": "%s"}%s\n' \
        "$i" "${STEP_NAME[$i]}" "${STEP_STATUS[$i]}" "$rc_json" "${STEP_DUR[$i]:-0}" \
        "${LOGFILE[$i]}" "${STEP_BLOCKING[$i]}" "${STEP_NOTE[$i]}" \
        "$([ "$i" -lt 9 ] && echo ',' || echo '')"
    done
    printf '  ]\n'
    printf '}\n'
  } > "$LOG_DIR/summary.json"
}

# ----------------------------------------------------------------------------
# Step 1/9: xcodegen generate
# ----------------------------------------------------------------------------
t0=$(date +%s)
run_cmd_retry "$LOG_DIR/01-xcodegen.log" "$XCODEGEN" generate
rc=$?; t1=$(date +%s)
if [ "$rc" -eq 0 ]; then mark 1 PASS "$rc" "$((t1 - t0))" ""; else mark 1 FAIL "$rc" "$((t1 - t0))" "xcodegen 失败，后续构建/测试/门禁将跳过"; fi

# ----------------------------------------------------------------------------
# Step 2/9: fixtures（幂等；独立步骤，xcodegen 失败也照跑）
# ----------------------------------------------------------------------------
t0=$(date +%s)
run_cmd_retry "$LOG_DIR/02-fixtures.log" bash scripts/make-fixtures.sh
rc=$?; t1=$(date +%s)
if [ "$rc" -eq 0 ]; then mark 2 PASS "$rc" "$((t1 - t0))" "幂等：缺失时生成，已存在时覆盖"; else mark 2 FAIL "$rc" "$((t1 - t0))" "fixtures 生成失败"; fi

# ----------------------------------------------------------------------------
# Step 3/9: 构建 CrateApp（门禁 .app 来源；CODE_SIGNING_ALLOWED=NO）
# ----------------------------------------------------------------------------
if [ "${STEP_STATUS[1]}" = "FAIL" ]; then
  skip_step 3 "Step 1 xcodegen 失败"
else
  t0=$(date +%s)
  run_cmd_retry "$LOG_DIR/03-build-app.log" \
    xcodebuild build -project "$PROJECT" -scheme CrateApp \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO
  rc=$?; t1=$(date +%s)
  if [ "$rc" -eq 0 ]; then mark 3 PASS "$rc" "$((t1 - t0))" ""; else mark 3 FAIL "$rc" "$((t1 - t0))" "构建失败，单测/门禁将跳过"; fi
fi

# ----------------------------------------------------------------------------
# Step 4/9: build-for-testing CrateUITests（app + UI 测试 bundle）
# ----------------------------------------------------------------------------
if [ "${STEP_STATUS[1]}" = "FAIL" ]; then
  skip_step 4 "Step 1 xcodegen 失败"
else
  t0=$(date +%s)
  run_cmd_retry "$LOG_DIR/04-build-uitests.log" \
    xcodebuild build-for-testing -project "$PROJECT" -scheme CrateUITests \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO
  rc=$?; t1=$(date +%s)
  if [ "$rc" -eq 0 ]; then mark 4 PASS "$rc" "$((t1 - t0))" ""; else mark 4 FAIL "$rc" "$((t1 - t0))" "UI 测试构建失败，UI 测试将跳过"; fi
fi

# ----------------------------------------------------------------------------
# Step 5/9: 容器重置（裁决 A：UI 阶段跑前 uninstall，失败容忍）
# ----------------------------------------------------------------------------
if [ "${STEP_STATUS[4]}" != "PASS" ]; then
  skip_step 5 "Step 4 UI 测试构建失败（无 UI 阶段）"
else
  t0=$(date +%s)
  { xcrun simctl uninstall "$UDID" "$BUNDLE_ID"; } > "$LOG_DIR/05-reset-container.log" 2>&1
  rc=$?; t1=$(date +%s)
  if [ "$rc" -eq 0 ]; then
    mark 5 PASS "$rc" "$((t1 - t0))" "已卸载 $BUNDLE_ID（跨运行污染重置；UI 测试将重装重播种）"
  else
    mark 5 PASS "$rc" "$((t1 - t0))" "容忍：uninstall rc=$rc（app 可能本来就没装；设备问题会由 UI 测试暴露）"
  fi
fi

# ----------------------------------------------------------------------------
# Step 6/9: 全量单测（CrateTests scheme；基线 ≥106 只作回退防护）
# ----------------------------------------------------------------------------
if [ "${STEP_STATUS[3]}" != "PASS" ]; then
  skip_step 6 "Step 3 构建失败"
else
  t0=$(date +%s)
  run_cmd_retry "$LOG_DIR/06-unit-tests.log" \
    xcodebuild test -project "$PROJECT" -scheme CrateTests \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO
  rc=$?; t1=$(date +%s)
  counted="$(parse_counts "$LOG_DIR/06-unit-tests.log" || true)"
  if [ -n "$counted" ]; then
    UNIT_COUNTED="$counted"
    unit_executed="${counted%% *}"
    if [ "$rc" -eq 0 ] && [ "$unit_executed" -lt "$MIN_UNIT_TESTS" ]; then
      mark 6 FAIL "$rc" "$((t1 - t0))" "计数回退：executed=$unit_executed < 基线 $MIN_UNIT_TESTS（测试丢失？）"
    elif [ "$rc" -eq 0 ]; then
      mark 6 PASS "$rc" "$((t1 - t0))" "executed=${counted%% *} failed=${counted##* }（基线 ≥$MIN_UNIT_TESTS）"
    else
      mark 6 FAIL "$rc" "$((t1 - t0))" "executed=${counted%% *} failed=${counted##* }"
    fi
  else
    if [ "$rc" -eq 0 ]; then
      UNIT_COUNTED=""
      mark 6 FAIL "$rc" "$((t1 - t0))" "退出码 0 但无法解析 Executed 计数——输出格式漂移、计数守卫失效（Fix round C：fail-open 改硬失败）"
    else
      mark 6 FAIL "$rc" "$((t1 - t0))" "测试失败（无 Executed 汇总行，详见日志）"
    fi
  fi
fi

# ----------------------------------------------------------------------------
# Step 7/9: UI 测试全量（seed 由测试自身 setUp 编排；跨运行污染已由 Step 5 重置）
# ----------------------------------------------------------------------------
if [ "${STEP_STATUS[4]}" != "PASS" ] || [ "${STEP_STATUS[5]}" = "SKIP" ]; then
  skip_step 7 "Step 4/5 失败或跳过"
else
  t0=$(date +%s)
  run_cmd_retry "$LOG_DIR/07-ui-tests.log" \
    xcodebuild test -project "$PROJECT" -scheme CrateUITests \
    -destination "platform=iOS Simulator,id=$UDID" \
    -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO
  rc=$?; t1=$(date +%s)
  counted="$(parse_counts "$LOG_DIR/07-ui-tests.log" || true)"
  if [ -n "$counted" ]; then
    UI_COUNTED="$counted"
    if [ "$rc" -eq 0 ] && [ "${counted%% *}" -lt "$MIN_UI_TESTS" ]; then
      mark 7 FAIL "$rc" "$((t1 - t0))" "计数回退：executed=${counted%% *} < 基线 $MIN_UI_TESTS（测试丢失？）"
    elif [ "$rc" -eq 0 ]; then
      mark 7 PASS "$rc" "$((t1 - t0))" "executed=${counted%% *} failed=${counted##* }（基线 ≥$MIN_UI_TESTS）"
    else
      mark 7 FAIL "$rc" "$((t1 - t0))" "UI 测试失败：executed=${counted%% *} failed=${counted##* }"
    fi
  else
    if [ "$rc" -eq 0 ]; then
      mark 7 FAIL "$rc" "$((t1 - t0))" "退出码 0 但无法解析 Executed 计数——输出格式漂移、计数守卫失效（Fix round C：fail-open 改硬失败）"
    else
      mark 7 FAIL "$rc" "$((t1 - t0))" "UI 测试失败（无 Executed 汇总行，详见日志）"
    fi
  fi
fi

# ----------------------------------------------------------------------------
# Step 8/9: 启动门禁（install → launch → PID 存活 → 无新崩溃 ips → terminate）
# 签名先例：CarPlay spike 实证 CODE_SIGNING_ALLOWED=NO 产物可直接 simctl install；
# 若 install 失败 → codesign --force --sign -（ad-hoc，含内嵌 appex）后重试一次。
# ----------------------------------------------------------------------------
gate_impl() {
  echo "=== gate: 确保设备 booted ==="
  xcrun simctl boot "$UDID" 2>&1 || true
  local i
  for i in $(seq 1 24); do
    if xcrun simctl list devices 2>/dev/null | grep -Fq "($UDID) (Booted)"; then
      echo "设备已 booted"
      break
    fi
    echo "等待 booted（$i/24）..."
    sleep 5
  done
  if ! xcrun simctl list devices 2>/dev/null | grep -Fq "($UDID) (Booted)"; then
    echo "GATE FAIL: 设备未能 booted"
    return 1
  fi

  echo "=== gate: install ==="
  if [ ! -d "$APP" ]; then
    echo "GATE FAIL: 产物不存在 $APP"
    return 1
  fi
  if ! xcrun simctl install "$UDID" "$APP" 2>&1; then
    echo "install 失败 → ad-hoc 重签（codesign --force --sign -，先 appex 后 app）后重试"
    codesign --force --sign - "$APP/PlugIns/CrateShareExt.appex" 2>&1 || true
    codesign --force --sign - "$APP" 2>&1 || true
    if ! xcrun simctl install "$UDID" "$APP" 2>&1; then
      echo "GATE FAIL: install 两次失败"
      return 1
    fi
  fi

  echo "=== gate: launch ==="
  local out pid
  out=$(xcrun simctl launch "$UDID" "$BUNDLE_ID" 2>&1)
  echo "$out"
  pid=$(printf '%s' "$out" | awk '{print $NF}')
  case "$pid" in
    ''|*[!0-9]*)
      echo "GATE FAIL: launch 未返回数字 PID（输出：$out）"
      return 1
      ;;
  esac
  echo "PID=$pid；等 5s 验存活"
  sleep 5
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "GATE FAIL: PID $pid 已消失（疑似启动即崩）"
    return 1
  fi
  echo "PID 存活 ✓"

  echo "=== gate: 崩溃 ips 检查（运行开始后的新 Crate*.ips）==="
  local crashes
  crashes=$(find "$HOME/Library/Logs/DiagnosticReports" -name 'Crate*.ips' \
    -newer "$LOG_DIR/.run-start" 2>/dev/null)
  if [ -n "$crashes" ]; then
    echo "GATE FAIL: 发现新崩溃报告："
    echo "$crashes"
    return 1
  fi
  echo "无新崩溃 ips ✓"

  echo "=== gate: terminate 清理 ==="
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>&1 || true
  echo "GATE PASS"
  return 0
}

if [ "${STEP_STATUS[3]}" != "PASS" ]; then
  skip_step 8 "Step 3 构建失败（无 .app 产物）"
else
  t0=$(date +%s)
  gate_impl 2>&1 | tee "$LOG_DIR/08-launch-gate.log"
  rc=${PIPESTATUS[0]}; t1=$(date +%s)
  if [ "$rc" -eq 0 ]; then
    mark 8 PASS "$rc" "$((t1 - t0))" "install/launch/PID 存活/无新崩溃 ips"
  else
    mark 8 FAIL "$rc" "$((t1 - t0))" "启动门禁失败（详见日志）"
  fi
fi

# ----------------------------------------------------------------------------
# 两阶段 summary.json — 第 1 阶段：初步版（Step 9 report.py 的消费入口）
# 步骤 1–8 真实状态 + Step 9=PENDING；留痕 summary-preliminary.json（最终版会
# 覆盖 summary.json）。必须在 Step 9 之前写入——否则 report.py 面对缺失文件 FAIL。
# ----------------------------------------------------------------------------
write_summary_json preliminary
cp "$LOG_DIR/summary.json" "$LOG_DIR/summary-preliminary.json"
printf '[summary] 初步版 summary.json 已写（步骤 1–8 真实状态 + Step 9 PENDING）；留痕 summary-preliminary.json\n'

# ----------------------------------------------------------------------------
# Step 9/9: report.py（缺失时跳过不算失败）
# 契约：python3 scripts/report.py <LOG_DIR>；消费上方初步版 summary.json。
# ----------------------------------------------------------------------------
if [ -x scripts/report.py ] || [ -f scripts/report.py ]; then
  t0=$(date +%s)
  python3 scripts/report.py "$LOG_DIR" 2>&1 | tee "$LOG_DIR/09-report.log"
  rc=${PIPESTATUS[0]}; t1=$(date +%s)
  if [ "$rc" -eq 0 ]; then mark 9 PASS "$rc" "$((t1 - t0))" ""; else mark 9 FAIL "$rc" "$((t1 - t0))" "report.py 执行失败"; fi
else
  t0=$(date +%s)
  mark 9 SKIP "" "0" "report.py 不存在，跳过（Task 10 待交付）"
  STEP_BLOCKING[9]="no"   # 非阻塞：不算 harness 失败
fi

# ----------------------------------------------------------------------------
# 摘要 + 统一退出（Step 9 之后；线性流程——report.py 失败/崩溃也必达此处，
# 最终版 summary.json 无条件写入）
# ----------------------------------------------------------------------------
overall="$(compute_overall 9)"

{
  printf '==== run-tests.sh 摘要 ====\n'
  printf 'run_id: %s\n设备: %s (%s)\n' "$RUN_ID" "$DEVICE_NAME" "$UDID"
  for i in 1 2 3 4 5 6 7 8 9; do
    printf '[%4s] %s (%ss) rc=%s %s\n' \
      "${STEP_STATUS[$i]}" "${STEP_NAME[$i]}" "${STEP_DUR[$i]}" "${STEP_RC[$i]}" \
      "${STEP_NOTE[$i]:+→ ${STEP_NOTE[$i]}}"
  done
  if [ -n "$UNIT_COUNTED" ]; then
    printf '单测计数: executed=%s failed=%s（基线 ≥%s）\n' "${UNIT_COUNTED%% *}" "${UNIT_COUNTED##* }" "$MIN_UNIT_TESTS"
  fi
  if [ -n "$UI_COUNTED" ]; then
    printf 'UI 计数: executed=%s failed=%s\n' "${UI_COUNTED%% *}" "${UI_COUNTED##* }"
  fi
  if [ "$overall" -eq 0 ]; then
    printf '结论: PASS\n'
  else
    printf '结论: FAIL（失败/阻塞跳过步骤见上）\n'
  fi
  printf '日志: %s\n' "$LOG_DIR"
} | tee "$LOG_DIR/summary.txt"

# summary.json 最终版（两阶段第 2 阶段；机读；含全 9 步真实状态）
write_summary_json final

# 人读报告再生（Fix round C）：TEST_REPORT.md 在 Step 9 消费的是初步 summary
# （overall=pending）——最终版写入后重跑 report.py，使人读工件反映真实裁决。
if [ -f scripts/report.py ]; then
  if python3 scripts/report.py "$LOG_DIR" > "$LOG_DIR/09-report-final.log" 2>&1; then
    printf '[report] TEST_REPORT.md 已再生（消费最终版 summary）\n' | tee -a "$LOG_DIR/summary.txt"
  else
    printf '[report] ⚠️ TEST_REPORT.md 再生失败（见 09-report-final.log）——该工件可能仍显示 pending\n' | tee -a "$LOG_DIR/summary.txt"
  fi
fi

if [ "$overall" -ne 0 ]; then
  exit 1
fi
exit 0