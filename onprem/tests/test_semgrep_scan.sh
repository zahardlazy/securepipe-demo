#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT=$(mktemp --suffix=.json)
trap 'rm -f "$OUT"' EXIT
bash "$ROOT/onprem/ci/scripts/run_semgrep.sh" json "$OUT"
python3 - "$OUT" <<'PY'
import json, sys
report = json.load(open(sys.argv[1], encoding="utf-8"))
errors = report.get("errors") or []
if errors:
    print("FAIL: Semgrep produced", len(errors), "parse errors")
    sys.exit(1)
print("PASS: Semgrep SAST scan completed without parse errors")
PY
