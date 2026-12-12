#!/usr/bin/env bash
# 在本机 1446 端口起一个临时 SMB2 服务（Phase 0 测试专用，账号 testuser/testpass）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PYTHONPATH="$ROOT/.tools/py39" /usr/bin/python3 "$ROOT/.tools/py39/bin/smbserver.py" \
  -smb2support -debug -port 1446 -username testuser -password testpass \
  media "$ROOT/media"
