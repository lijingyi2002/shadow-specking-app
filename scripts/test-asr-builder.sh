#!/usr/bin/env bash
# ASRSubtitleBuilder 纯逻辑测试：过滤、分段、时间、SRT 与缓存路径。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-asr-builder-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/Player/SRTParser.swift" \
  "$ROOT/ios/ShadowReading/ASRSubtitleBuilder.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/ASRSubtitleBuilderTests.swift" \
  -o "$OUT"
"$OUT"
