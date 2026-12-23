#!/usr/bin/env bash
# FavoriteSentenceMigration 纯逻辑测试：旧收藏按新台本时间范围展开并保持幂等。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-favorite-migration-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/Player/SRTParser.swift" \
  "$ROOT/ios/ShadowReading/Diagnostics.swift" \
  "$ROOT/ios/ShadowReading/FavoriteSentenceStore.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/FavoriteSentenceMigrationTests.swift" \
  -o "$OUT"
"$OUT"
