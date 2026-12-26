#!/usr/bin/env bash
# SpeakingFeedback：录音反馈词序列对齐、语速/停顿分析与控制器状态。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-speaking-feedback-tests"
CACHE="/tmp/shadow-reading-speaking-feedback-module-cache"
mkdir -p "$CACHE"

xcrun swiftc -Onone -parse-as-library -module-cache-path "$CACHE" \
  "$ROOT/ios/ShadowReading/Player/SpeakingFeedbackPolicy.swift" \
  "$ROOT/ios/ShadowReading/Player/SpeechTimingAnalyzer.swift" \
  "$ROOT/ios/ShadowReading/Player/RecordingFeedbackController.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/RecordingFeedbackControllerTests.swift" \
  "$ROOT/tests/SpeakingFeedbackPolicyTests.swift" \
  -framework Combine \
  -o "$OUT"
"$OUT"
