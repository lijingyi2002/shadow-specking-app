#!/usr/bin/env bash
# 下载 MobileVLCKit 3.7.2 并把设备 slice 放到 vendor/MobileVLCKit.framework。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/vendor/MobileVLCKit.framework"
if [ -d "$OUT" ]; then
  echo "已存在: $OUT"
  exit 0
fi
URL='https://downloads.videolan.org/pub/cocoapods/prod/MobileVLCKit-3.7.2-3e42ae47-79128878.tar.xz'
SIZE=263809788
WORK="$ROOT/.tools/vlc"
mkdir -p "$WORK"
if [ ! -f "$WORK/MobileVLCKit.tar.xz" ]; then
  echo "下载 MobileVLCKit (~252MB)..."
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
mkdir -p "$ROOT/vendor"
cp -R "$WORK/extracted/MobileVLCKit-binary/MobileVLCKit.xcframework/ios-arm64_armv7_armv7s/MobileVLCKit.framework" "$OUT"
echo "完成: $OUT（LGPL-2.1，注意合规）"
