#!/usr/bin/env bash
# onprem/demo-live/prepare.sh - warm + check the lab for the LIVE demo.
# Allowed: start/check infrastructure, warm scanner caches (trivy DB, semgrep
# rules). NOT allowed: run any demo interaction and store results for playback.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
HERE="$(cd "$(dirname "$0")" && pwd)"
ONPREM="$(cd "$HERE/.." && pwd)"

say() { printf '==> %s\n' "$*"; }

say "1. lab stack (up.sh is idempotent)"
"$ONPREM/up.sh" >/dev/null 2>&1 || { echo "ERROR: up.sh failed" >&2; exit 1; }

say "2. GUI port-forwards (18080 needed by Check production)"
"$ONPREM/demo/start-gui.sh" >/dev/null 2>&1 || { echo "ERROR: start-gui.sh failed" >&2; exit 1; }

say "3. tools"
for t in gitleaks trivy cosign kubectl; do
    command -v "$t" >/dev/null || { echo "ERROR: missing $t" >&2; exit 1; }
done
[ -x "$HOME/venvs/semgrep/bin/semgrep" ] || { echo "ERROR: semgrep venv missing" >&2; exit 1; }

say "4. warm trivy vulnerability DB (clean scan of the untouched repo)"
cd "$HOME/dev1/securepipe-demo"
trivy fs --cache-dir "$HERE/run/trivy-cache" --ignorefile .trivyignore \
    --format json --output /dev/null --exit-code 0 --quiet . || \
    { echo "ERROR: trivy warmup failed" >&2; exit 1; }

say "5. warm semgrep rules cache (clean scan of the untouched repo)"
"$HOME/venvs/semgrep/bin/semgrep" scan --config auto --json --quiet \
    --output /tmp/demo-live-warm-semgrep.json >/dev/null 2>&1 || \
    { echo "ERROR: semgrep warmup failed" >&2; exit 1; }
rm -f /tmp/demo-live-warm-semgrep.json

say "6. services reachable"
CA="$HOME/lab-certs/lab-rootCA.pem"
for u in https://gitlab.lab.local/users/sign_in https://harbor.lab.local/api/v2.0/ping https://vault.lab.local/v1/sys/health; do
    code=$(curl -s -o /dev/null -w '%{http_code}' -m 15 --cacert "$CA" "$u")
    [ "$code" = "200" ] || { echo "ERROR: $u -> $code" >&2; exit 1; }
done
sealed=$(curl -s -m 10 --cacert "$CA" https://vault.lab.local/v1/sys/health | python3 -c 'import json,sys;print(json.load(sys.stdin)["sealed"])')
[ "$sealed" = "False" ] || { echo "ERROR: vault sealed" >&2; exit 1; }

say "7. kyverno ready + demo-unsigned image present"
kubectl wait --for=condition=Ready pod -l app.kubernetes.io/instance=kyverno -n kyverno --timeout=120s >/dev/null
HPASS="$(cat "$HOME/secrets/harbor-admin-password")"
code=$(curl -s -o /dev/null -w '%{http_code}' -m 15 --cacert "$CA" \
    -u "admin:$HPASS" \
    "https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/demo-unsigned/artifacts")
[ "$code" = "200" ] || { echo "ERROR: harbor demo-unsigned repo missing" >&2; exit 1; }

echo "PREPARE: OK"
