#!/usr/bin/env bash
# Wait for a lab GitLab pipeline and print failed job logs. Usage: wait-pipeline.sh <id>
set -uo pipefail
cd "$(dirname "$0")/../../.."
out=""
for _ in $(seq 1 110); do
    out=$(python3 onprem/scripts/run-pipeline.py show "$1" 2>&1)
    case "$(head -1 <<<"$out")" in *success|*failed|*canceled) break ;; esac
    sleep 5
done
echo "$out"
for job in $(awk '$3=="failed"{print $1}' <<<"$out"); do
    echo "=== job $job"; python3 onprem/scripts/run-pipeline.py log "$job" | tail -30
done
head -1 <<<"$out" | grep -q 'success$'
