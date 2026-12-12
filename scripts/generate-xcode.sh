#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/.tools/xcodegen/bin/xcodegen" generate --spec "$ROOT/ios/project.yml" --project "$ROOT/ios"
