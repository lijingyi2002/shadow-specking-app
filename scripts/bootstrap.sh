#!/usr/bin/env bash
# Phase 0 工具链：XcodeGen + JDK 21 + Gradle + 可选 impacket 测试 SMB。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
mkdir -p .tools

if [[ ! -x .tools/xcodegen/bin/xcodegen ]]; then
  echo "==> XcodeGen"
  curl -L --fail --max-time 300 -o .tools/xcodegen.zip \
    https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
  unzip -q .tools/xcodegen.zip -d .tools
fi

if ! find .tools/jdk -maxdepth 4 -name Home -type d | grep -q .; then
  echo "==> JDK 21 (Corretto)"
  curl -L --fail --max-time 900 -o .tools/jdk/corretto.tar.gz \
    https://corretto.aws/downloads/latest/amazon-corretto-21-aarch64-macos-jdk.tar.gz
  tar -xzf .tools/jdk/corretto.tar.gz -C .tools/jdk
fi

if [[ ! -x .tools/gradle/gradle-8.14.3/bin/gradle ]]; then
  echo "==> Gradle 8.14.3"
  curl -L --fail --max-time 600 -o .tools/gradle/gradle.zip \
    https://mirrors.cloud.tencent.com/gradle/gradle-8.14.3-bin.zip
  unzip -q .tools/gradle/gradle.zip -d .tools/gradle
fi

if [[ ! -d .tools/py39/impacket && "${INSTALL_TEST_SMB:-1}" == "1" ]]; then
  echo "==> impacket (仅用于本机临时 SMB 测试)"
  /usr/bin/python3 -m pip install --target .tools/py39 impacket
fi

echo "工具链就绪。下一步："
echo "  ./scripts/make-test-media.sh"
echo "  ./scripts/build-core.sh"
echo "  ./scripts/generate-xcode.sh"
