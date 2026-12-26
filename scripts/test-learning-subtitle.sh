#!/usr/bin/env bash
# LearningSubtitle：字幕学习循环、离线关键词选择、六档倍速与快捷键。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DB="$ROOT/ios/ShadowReading/Resources/offline_dictionary.sqlite"
OUT="/tmp/shadow-reading-learning-subtitle-tests"
CACHE="/tmp/shadow-reading-learning-module-cache"

if [[ ! -f "$DB" ]]; then
  echo "LEARNING_SUBTITLE_FAIL: 缺少 $DB" >&2
  exit 1
fi

BEFORE="$(shasum -a 256 "$DB" | awk '{print $1}')"
mkdir -p "$CACHE"

xcrun swiftc -Onone -parse-as-library -module-cache-path "$CACHE" \
  "$ROOT/ios/ShadowReading/Player/LearningSubtitlePolicy.swift" \
  "$ROOT/ios/ShadowReading/Player/LearningSubtitleKeywordService.swift" \
  "$ROOT/ios/ShadowReading/OfflineDictionaryService.swift" \
  "$ROOT/ios/ShadowReading/Player/PlaybackInteractionPolicy.swift" \
  "$ROOT/ios/ShadowReading/ShortcutSettings.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/LearningSubtitleKeywordServiceTests.swift" \
  "$ROOT/tests/LearningSubtitlePolicyTests.swift" \
  -lsqlite3 \
  -o "$OUT"
"$OUT" "$DB"

AFTER="$(shasum -a 256 "$DB" | awk '{print $1}')"
if [[ "$BEFORE" != "$AFTER" ]]; then
  echo "LEARNING_SUBTITLE_FAIL: 测试改动了离线词典数据库" >&2
  exit 1
fi
for suffix in -wal -shm -journal; do
  if [[ -e "$DB$suffix" ]]; then
    echo "LEARNING_SUBTITLE_FAIL: 生成了 $DB$suffix" >&2
    exit 1
  fi
done
echo "LearningSubtitle dictionary unchanged: sha256=$AFTER"
