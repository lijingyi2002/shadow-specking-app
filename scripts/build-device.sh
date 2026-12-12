#!/usr/bin/env bash
# 用法：./scripts/build-device.sh <iPad-UDID>
# 前置：Xcode 已登录 Apple ID；iPad 已配对并开启开发者模式；先运行 build-core.sh。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID="${1:?需要 iPad UDID}"
xcodebuild -project "$ROOT/ios/ShadowReading.xcodeproj" \
  -scheme ShadowReading -configuration Debug \
  -destination "platform=iOS,id=$UDID" \
  -derivedDataPath "$ROOT/ios/DerivedData" \
  -allowProvisioningUpdates build
echo "App: $ROOT/ios/DerivedData/Build/Products/Debug-iphoneos/ShadowReading.app"
