#!/usr/bin/env bash
# 下载 VLCKit 4.0（2026-12-17，含 vlc!11022 display layer flush 修复）并放入 vendor/VLCKit.framework。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/vendor/VLCKit.framework"
VERSION="4.0-20261217-1231"
WORK="$ROOT/.tools/vlckit4"
MARKER="$WORK/.installed-version"
ZIP="$WORK/VLCKit-$VERSION.zip"
SIZE=874168329
mkdir -p "$WORK"
if [ -d "$OUT" ] && [ -f "$MARKER" ] && [ "$(cat "$MARKER")" = "$VERSION" ]; then
  echo "已存在: $OUT ($VERSION)"
  exit 0
fi
if [ ! -s "$ZIP" ]; then
  echo "下载 VLCKit $VERSION (~874MB)..."
  URL="https://download.videolan.org/cocoapods/prod/VLCKit-$VERSION.zip"
  PARTS="$WORK/parts-$VERSION"
  rm -rf "$PARTS" && mkdir -p "$PARTS"
  workers=16
  chunk=$(( (SIZE + workers - 1) / workers ))
  for i in $(seq 0 $((workers-1))); do
    start=$((i*chunk)); end=$((start+chunk-1)); [ "$end" -ge "$SIZE" ] && end=$((SIZE-1))
    curl -sSL --fail --retry 5 --retry-delay 2 -r "${start}-${end}" -o "$PARTS/$(printf '%02d' "$i")" "$URL" &
  done
  wait
  cat "$PARTS"/* > "$ZIP"
fi
unzip -tq "$ZIP" >/dev/null
rm -rf "$WORK/extracted" && mkdir -p "$WORK/extracted"
unzip -q "$ZIP" 'VLCKit.xcframework/ios-arm64/VLCKit.framework/*' -d "$WORK/extracted"
rm -rf "$OUT"; mkdir -p "$ROOT/vendor"
cp -R "$WORK/extracted/VLCKit.xcframework/ios-arm64/VLCKit.framework" "$OUT"
printf '%s\n' "$VERSION" > "$MARKER"
echo "完成: $OUT（$VERSION，LGPL-2.1，注意合规）"
