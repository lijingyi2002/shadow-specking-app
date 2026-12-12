#!/usr/bin/env bash
# 生成 Phase 0 测试视频（60s H.264/AAC）并复制双语 SRT。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT/media"
FFMPEG="${FFMPEG:-$(command -v ffmpeg || true)}"
if [[ -z "$FFMPEG" ]]; then
  FFMPEG="$ROOT/../shadow-reading/node_modules/ffmpeg-static/ffmpeg"
fi
if [[ ! -x "$FFMPEG" ]]; then
  echo "找不到 ffmpeg；请设置 FFMPEG=/path/to/ffmpeg" >&2
  exit 1
fi
if [[ ! -f "$ROOT/media/demo.mp4" ]]; then
  "$FFMPEG" -hide_banner -loglevel error -y \
    -f lavfi -i "testsrc2=size=1280x720:rate=30" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 60 -c:v libx264 -preset veryfast -pix_fmt yuv420p \
    -c:a aac -b:a 128k "$ROOT/media/demo.mp4"
fi
cp "$ROOT/scripts/fixtures/demo.srt" "$ROOT/media/demo.srt"
echo "测试媒体: $ROOT/media"
