#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
python3 "$ROOT/tests/fixtures/fm-blocked-tool-report.py" "$ROOT/bin/fm-blocked-tool-report"
