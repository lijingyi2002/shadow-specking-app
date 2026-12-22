#!/usr/bin/env bash
# SMBSerialGate 纯逻辑测试（不依赖 NAS / 设备 / AMSMB2）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/shadow-reading-smb-gate-tests"
xcrun swiftc -O -parse-as-library \
  "$ROOT/ios/ShadowReading/SMB/SMBSerialGate.swift" \
  "$ROOT/tests/Support/TestSupport.swift" \
  "$ROOT/tests/SMBSerialGateTests.swift" \
  -o "$OUT"
"$OUT"
