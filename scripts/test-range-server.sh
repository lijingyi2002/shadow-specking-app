#!/usr/bin/env bash
# LocalRangeServer 本机集成测试：真实起监听 + 本机 HTTP，验证 Range 语义与 Source 生命周期。
# SMBClient / Diagnostics 用 tests/Support/RangeServerStubs.swift 替身，不依赖 NAS / 设备。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-range-server-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/Player/LocalRangeServer.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/Support/RangeServerStubs.swift" \
  "$ROOT/tests/LocalRangeServerTests.swift" \
  -o "$OUT"
"$OUT"
