#!/usr/bin/env bash
# 编译 KMP 共享核心，产出 iOS arm64 静态 framework。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
JAVA_HOME="$(find "$ROOT/.tools/jdk" -maxdepth 4 -name Home -type d | head -1)"
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"
export GRADLE_USER_HOME="$ROOT/.tools/gradle-home"
mkdir -p "$GRADLE_USER_HOME"
"$ROOT/.tools/gradle/gradle-8.14.3/bin/gradle" -p "$ROOT/core" \
  :linkDebugFrameworkIosArm64 :macosArm64Test --no-daemon
echo "framework: $ROOT/core/build/bin/iosArm64/debugFramework/SRTCore.framework"
