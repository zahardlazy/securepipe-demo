#!/usr/bin/env bash
# onprem/demo/demo-prep.sh - prepare the lab for the "3 loi" live demo.
# Order: reset-demo.sh -> start-gui.sh -> dev1 clone to gitlab main -> hook PATH
#        hardening -> refresh case3-signed.yaml -> readiness list (incl. image line).
# Safe to run twice. Secrets are read from ~/secrets and never printed.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"
export GIT_TERMINAL_PROMPT=0
REPO="$HOME/securepipe-demo"
CA="$HOME/.local/share/mkcert/rootCA.pem"

echo "=== 1/5 reset-demo.sh ==="
bash "$REPO/onprem/demo/reset-demo.sh" || { echo "PREP-FAIL: reset-demo.sh"; exit 1; }

echo "=== 2/5 start-gui.sh ==="
bash "$REPO/onprem/demo/start-gui.sh" || { echo "PREP-FAIL: start-gui.sh"; exit 1; }

echo "=== 3/5 dev1 clone -> gitlab main ==="
cd "$HOME/dev1/securepipe-demo" || { echo "PREP-FAIL: dev1 clone missing"; exit 1; }
git checkout main || echo "WARN: checkout main failed (dirty clone?)"
git pull --ff-only origin main || echo "WARN: pull failed (network/creds?)"
echo "branch: $(git branch --show-current)  head: $(git log --oneline -1)"
DIRTY=$(git status --porcelain)
if [ -z "$DIRTY" ]; then echo "clone clean: yes"; else echo "clone clean: NO"; echo "$DIRTY"; fi
H=.git/hooks/pre-commit
if [ -f "$H" ] && ! grep -q 'local/bin' "$H"; then
  sed -i '2i export PATH="$HOME/.local/bin:$PATH"' "$H"
  echo "hook PATH hardening: re-applied"
else
  echo "hook PATH hardening: present"
fi

echo "=== 4/5 refresh case3-signed.yaml ==="
IMG=$(docker exec k3d-securepipe-server-0 kubectl -n securepipe-app get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}')
if [ -z "$IMG" ]; then echo "PREP-FAIL: cannot read deployment image"; exit 1; fi
printf 'apiVersion: v1\nkind: Pod\nmetadata:\n  name: demo-da-ky\n  namespace: securepipe-app\nspec:\n  containers:\n    - name: app\n      image: %s\n' "$IMG" > "$REPO/onprem/demo/case3-signed.yaml"
echo "case3-signed.yaml image: $IMG"

echo "=== 5/5 readiness ==="
for c in edge gitlab vault gitlab-runner; do
  printf 'container %s: %s\n' "$c" "$(docker inspect --format '{{.State.Health.Status}}' "$c" 2>/dev/null || echo missing)"
done
printf 'harbor health: %s\n' "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" https://harbor.lab.local/api/v2.0/health)"
printf 'gitlab sign-in: %s\n' "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" https://gitlab.lab.local/users/sign_in)"
printf 'vault sealed: %s\n' "$(curl -s --cacert "$CA" https://vault.lab.local/v1/sys/health | python3 -c 'import sys,json; print(json.load(sys.stdin)["sealed"])' 2>/dev/null || echo unknown)"
printf 'k3d node Ready: %s\n' "$(docker exec k3d-securepipe-server-0 kubectl get node k3d-securepipe-server-0 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo unknown)"
printf 'headlamp 14466: %s\n' "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:14466/)"
printf 'policy-reporter 18082: %s\n' "$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18082/)"
printf 'app 18080: %s\n' "$(curl -s http://127.0.0.1:18080/ || echo UNREACHABLE)"
echo
echo "URLs: Headlamp http://127.0.0.1:14466 (token: ~/secrets/headlamp-token) | Policy Reporter http://127.0.0.1:18082 | App http://127.0.0.1:18080"
echo "GitLab: https://gitlab.lab.local (dev1 / reviewer1; passwords: ~/secrets/gitlab-dev1-password, ~/secrets/gitlab-reviewer1-password)"
echo "CASE 3 IMAGE LINE (paste into Headlamp):"
echo "      image: $IMG"
echo "case3 YAMLs: $REPO/onprem/demo/case3-foreign.yaml (expect DENIED) / $REPO/onprem/demo/case3-signed.yaml (expect Running)"
echo "REMINDER: keep one Ubuntu window open (or background: wsl -d Ubuntu-24.04 -- sleep infinity) - WSL shuts the lab down ~60s after the last console closes."
echo "PREP-DONE"