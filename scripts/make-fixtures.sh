#!/usr/bin/env bash
# make-fixtures.sh — 生成 UI 测试用音频 fixtures（自动化测试系统 Task 5）
#
# 用法:   bash scripts/make-fixtures.sh
# 输出:   仓库根 TestFixtures/（gitignored；幂等，重跑直接覆盖）
# 依赖:   ffmpeg（ffprobe 可选，仅验证用）
# 说明:   全部从合成源（lavfi sine）生成，不依赖 owner 真实样本；
#         真实样本仅经环境变量 CRATE_REAL_SAMPLES_DIR 供可选 spike 使用，永不入库。
set -euo pipefail

# 以脚本自身位置定位仓库根，保证任意 cwd 下执行结果一致
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$REPO_ROOT/TestFixtures"
mkdir -p "$OUT"

# 合成源：440Hz 正弦、44.1kHz、3 秒、单声道（短 + 小体积）
SRC="sine=frequency=440:sample_rate=44100:duration=3"
FF_ARGS=(-hide_banner -loglevel error -y -f lavfi -i "$SRC" -ac 1)

# 1) AAC / m4a
ffmpeg "${FF_ARGS[@]}" -c:a aac "$OUT/sample_a.m4a"

# 2) MP3（libmp3lame VBR）
ffmpeg "${FF_ARGS[@]}" -c:a libmp3lame -q:a 4 "$OUT/sample_b.mp3"

# 3) WAV（PCM 16-bit）
ffmpeg "${FF_ARGS[@]}" -c:a pcm_s16le "$OUT/sample_c.wav"

# 4) rejection.ape —— 白名单外拒绝用例。
#    ffmpeg 只有 Monkey's Audio 解码能力、没有编码器，无法真正生成 .ape；
#    测试只关心扩展名白名单拒绝逻辑（LibraryStore.audioExtensions 不含 "ape"），
#    因此用任意字节 + .ape 扩展名生成假文件即可。
printf 'FAKE-APE-FIXTURE:not-a-real-ape\n' > "$OUT/rejection.ape"

# 5) 中文 + 空格文件名用例（验证索引/导入对非常规文件名的处理；shell 引号必须完整）
ffmpeg "${FF_ARGS[@]}" -c:a aac "$OUT/中文 测试 曲目.m4a"

echo "fixtures 生成完成 → $OUT"
ls -1 "$OUT"