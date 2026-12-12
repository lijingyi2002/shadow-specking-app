#!/usr/bin/env bash
# 在本机起一个临时 SMB2 服务（仅本地测试）。
# 凭据不要写死：SMB_TEST_USER / SMB_TEST_PASS / SMB_TEST_PORT 可覆盖。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SMB_TEST_USER="${SMB_TEST_USER:-testuser}"
SMB_TEST_PASS="${SMB_TEST_PASS:-testpass}"
SMB_TEST_PORT="${SMB_TEST_PORT:-1446}"
PYTHONPATH="$ROOT/.tools/py39" /usr/bin/python3 "$ROOT/.tools/py39/bin/smbserver.py" \
  -smb2support -debug -port "$SMB_TEST_PORT" -username "$SMB_TEST_USER" -password "$SMB_TEST_PASS" \
  media "$ROOT/media"
