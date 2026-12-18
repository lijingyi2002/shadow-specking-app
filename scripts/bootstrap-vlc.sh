#!/usr/bin/env bash
# 下载 MobileVLCKit 3.7.5（稳定 3.x）并把设备 slice 放到 vendor/MobileVLCKit.framework。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/vendor/MobileVLCKit.framework"
VERSION="3.7.5"
MARKER="$ROOT/vendor/.vlc-version"
if [ -d "$OUT" ] && [ -f "$MARKER" ] && [ "$(cat "$MARKER")" = "$VERSION" ]; then
  echo "已存在: $OUT ($VERSION)"
  exit 0
fi
URL='https://downloads.videolan.org/pub/cocoapods/prod/MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz'
SIZE=232853416
WORK="$ROOT/.tools/vlc-$VERSION"
mkdir -p "$WORK"
if [ ! -f "$WORK/MobileVLCKit.tar.xz" ]; then
  echo "下载 MobileVLCKit $VERSION (~222MB)..."
  workers=16
  chunk=$(( (SIZE + workers - 1) / workers ))
  for i in $(seq 0 $((workers-1))); do
    start=$((i*chunk)); end=$((start+chunk-1)); [ "$end" -ge "$SIZE" ] && end=$((SIZE-1))
    curl -sL --max-time 900 -r "${start}-${end}" -o "$WORK/chunk.$(printf '%02d' "$i")" "$URL" &
  done
  wait
  cat "$WORK"/chunk.* > "$WORK/MobileVLCKit.tar.xz"
fi
rm -rf "$WORK/extracted"
mkdir -p "$WORK/extracted"
tar -xf "$WORK/MobileVLCKit.tar.xz" -C "$WORK/extracted"
rm -rf "$OUT"
mkdir -p "$ROOT/vendor"
cp -R "$WORK/extracted/MobileVLCKit-binary/MobileVLCKit.xcframework/ios-arm64_armv7_armv7s/MobileVLCKit.framework" "$OUT"
echo "$VERSION" > "$MARKER"
echo "完成: $OUT（$VERSION，LGPL-2.1，注意合规）"
