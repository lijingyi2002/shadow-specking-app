#!/usr/bin/env bash
# OfflineDictionary：只读 SQLite、词形反查、元数据、例句与本地优先路径。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DB="$ROOT/ios/ShadowReading/Resources/offline_dictionary.sqlite"
OUT="/tmp/shadow-reading-offline-dictionary-tests"

if [[ ! -f "$DB" ]]; then
  echo "OFFLINE_DICTIONARY_FAIL: 缺少 $DB" >&2
  exit 1
fi

BEFORE="$(shasum -a 256 "$DB" | awk '{print $1}')"
for suffix in -wal -shm -journal; do
  if [[ -e "$DB$suffix" ]]; then
    echo "OFFLINE_DICTIONARY_FAIL: 测试前发现残留 $DB$suffix" >&2
    exit 1
  fi
done

xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/OfflineDictionaryService.swift" \
  "$ROOT/ios/ShadowReading/DictionaryService.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/OfflineDictionaryTests.swift" \
  -lsqlite3 \
  -o "$OUT"
"$OUT" "$DB"

AFTER="$(shasum -a 256 "$DB" | awk '{print $1}')"
if [[ "$BEFORE" != "$AFTER" ]]; then
  echo "OFFLINE_DICTIONARY_FAIL: 测试改动了数据库 SHA-256" >&2
  exit 1
fi
for suffix in -wal -shm -journal; do
  if [[ -e "$DB$suffix" ]]; then
    echo "OFFLINE_DICTIONARY_FAIL: 测试后生成了 $DB$suffix" >&2
    exit 1
  fi
done
echo "OfflineDictionary file unchanged: sha256=$AFTER"
