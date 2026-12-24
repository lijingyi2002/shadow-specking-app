#!/usr/bin/env bash
# PlaybackInteractionPolicy：后台恢复 Range server 与字幕开关真值表。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-playback-interaction-policy-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/Player/PlaybackInteractionPolicy.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/PlaybackInteractionPolicyTests.swift" \
  -o "$OUT"
"$OUT"
