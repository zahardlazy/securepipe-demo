#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
FORMAT="${1:?usage: run_semgrep.sh json|sarif output}"
OUT="${2:?usage: run_semgrep.sh json|sarif output}"
case "$FORMAT" in json|sarif) ;; *) echo "unsupported format: $FORMAT" >&2; exit 2 ;; esac
mkdir -p "$(dirname "$OUT")"
export SEMGREP_SRC_DIRECTORY="$ROOT"
if command -v semgrep >/dev/null 2>&1; then
    semgrep scan --config auto "--$FORMAT" app Dockerfile > "$OUT"
else
    docker run --rm -v "$ROOT:/src:ro" -w /src \
        semgrep/semgrep:1.181.0 semgrep scan --config auto "--$FORMAT" app Dockerfile > "$OUT"
fi
test -s "$OUT"
python3 - "$FORMAT" "$OUT" <<'PY'
import json, sys
fmt, path = sys.argv[1], sys.argv[2]
data = json.load(open(path, encoding="utf-8"))
if fmt == "json":
    errors = data.get("errors") or []
else:
    errors = [n for run in data.get("runs", [])
              for invocation in run.get("invocations", [])
              for n in invocation.get("toolExecutionNotifications", [])
              if n.get("level") == "error"]
if errors:
    print(f"Semgrep produced {len(errors)} parse/tool errors", file=sys.stderr)
    sys.exit(1)
PY
