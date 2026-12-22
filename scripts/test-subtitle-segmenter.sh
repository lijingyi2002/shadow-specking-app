#!/usr/bin/env bash
# SubtitleSegmenter 纯逻辑测试：碎片合并规则与合并后 id 重新编号。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-segmenter-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/Player/SRTParser.swift" \
  "$ROOT/ios/ShadowReading/SubtitleSegmenter.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/SubtitleSegmenterTests.swift" \
  -o "$OUT"
"$OUT"
