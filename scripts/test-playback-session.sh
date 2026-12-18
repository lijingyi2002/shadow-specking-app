#!/usr/bin/env bash
# 纯逻辑测试 PlaybackSession（不依赖 NAS / 设备 / 播放器）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-session-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/Player/SRTParser.swift" \
  "$ROOT/ios/ShadowReading/Playback/PlaybackSession.swift" \
  "$ROOT/tests/PlaybackSessionTests.swift" \
  -o "$OUT"
"$OUT"
