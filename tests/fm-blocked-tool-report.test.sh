#!/usr/bin/env bash
# Collector contract for redaction, read-only sources, and private reports.
set -euo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
python3 "$ROOT/tests/fixtures/fm-blocked-tool-report.py" "$ROOT/bin/fm-blocked-tool-report.py"
