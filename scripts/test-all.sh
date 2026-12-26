#!/usr/bin/env bash
# 本机可跑的全部自动测试（不需要 NAS / 设备）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

echo "== PlaybackSession 纯逻辑 =="
"$ROOT/scripts/test-playback-session.sh"

echo
echo "== PlaybackInteractionPolicy 后台恢复与字幕开关 =="
"$ROOT/scripts/test-playback-interaction-policy.sh"

echo
echo "== LearningSubtitle 学习字幕、关键词与六档倍速 =="
"$ROOT/scripts/test-learning-subtitle.sh"

echo
echo "== SpeakingFeedback 录音反馈词序列对齐与语速/停顿 =="
"$ROOT/scripts/test-speaking-feedback.sh"

echo
echo "== SMBSerialGate 串行闸门 =="
"$ROOT/scripts/test-smb-gate.sh"

echo
echo "== LocalRangeServer Range/Source 生命周期 =="
"$ROOT/scripts/test-range-server.sh"

echo
echo "== SubtitleSegmenter 合并与编号 =="
"$ROOT/scripts/test-subtitle-segmenter.sh"

echo
echo "== ASRSubtitleBuilder 分段与 SRT =="
"$ROOT/scripts/test-asr-builder.sh"

echo
echo "== OfflineDictionary 离线词典与词形反查 =="
"$ROOT/scripts/test-offline-dictionary.sh"

echo
echo "== FavoriteSentenceMigration 收藏展开 =="
"$ROOT/scripts/test-favorite-migration.sh"

echo
echo "全部本机测试通过"
