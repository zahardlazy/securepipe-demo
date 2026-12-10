#!/usr/bin/env bash
# onprem/portal/setup.sh - SecurePipe portal = upstream Red Hat Developer Hub Local
# (github.com/redhat-developer/rhdh-local) + this folder's config. Nothing is forked:
# the upstream repo is cloned to ~/rhdh-local at a pinned commit and our files are
# copied into the paths its README documents for local overrides.
# Writes ~/rhdh-local/.env (mode 600) from ~/secrets and the dashboard's read-only
# credentials; prints no secret.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ONPREM=$(cd "$HERE/.." && pwd)
RHDH=${RHDH_LOCAL:-$HOME/rhdh-local}
RHDH_COMMIT=9bbe02d                       # rhdh-local main, RHDH 2.1.0
CA=$HOME/lab-certs/lab-rootCA.pem
KUBECTL=${KUBECTL:-$HOME/.local/bin/kubectl}
say() { printf '[portal] %s\n' "$*" >&2; }
die() { printf '[portal] ERROR: %s\n' "$*" >&2; exit 1; }

[ -d "$RHDH/.git" ] || git clone -q https://github.com/redhat-developer/rhdh-local.git "$RHDH"
git -C "$RHDH" fetch -q --depth 50 origin main 2>/dev/null || true
git -C "$RHDH" -c advice.detachedHead=false checkout -q "$RHDH_COMMIT" || die "cannot check out rhdh-local $RHDH_COMMIT"
say "rhdh-local at $(git -C "$RHDH" log --oneline -1)"

install -m 644 "$HERE/compose.override.yaml" "$RHDH/compose.override.yaml"
install -m 644 "$HERE/app-config.local.yaml" "$RHDH/configs/app-config/app-config.local.yaml"
install -m 644 "$HERE/dynamic-plugins.override.yaml" "$RHDH/configs/dynamic-plugins/dynamic-plugins.override.yaml"
mkdir -p "$HERE/catalog/generated"
[ -s "$HERE/catalog/generated/machines.yaml" ] || printf '{"apiVersion":"backstage.io/v1alpha1","kind":"Location","metadata":{"name":"machines-pending"},"spec":{"targets":[]}}\n' > "$HERE/catalog/generated/machines.yaml"

# --- secrets -> ~/rhdh-local/.env (never printed) ---
DASH_ENV=${DASH_ENV:-$ONPREM/dashboard/.env}
envget() { grep -E "^$1=" "$DASH_ENV" | head -1 | cut -d= -f2-; }
GITLAB_TOKEN=$(envget GITLAB_TOKEN); [ -n "$GITLAB_TOKEN" ] || die "GITLAB_TOKEN missing in $DASH_ENV"
K8S_TOKEN=$(cat "$HOME/secrets/headlamp-token")   # read-only ServiceAccount (ClusterRole securepipe-readonly)
K8S_CA_DATA=$("$KUBECTL" config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
SONARQUBE_TOKEN=$(curl -fsS --cacert "$CA" -H "X-Vault-Token: $(cat "$HOME/secrets/vault-root-token")" \
    https://vault.lab.local/v1/kv/data/ci/sonarqube | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["data"]["token"])') \
    || die "cannot read kv/ci/sonarqube from Vault (unsealed?)"
TOKF=$HOME/secrets/portal-join-token
[ -s "$TOKF" ] || { umask 077; python3 -c 'import secrets; print(secrets.token_hex(24))' > "$TOKF"; }
mkdir -p "$RHDH/configs/extra-files"
{ cat "$CA"; printf '%s' "$K8S_CA_DATA" | base64 -d; } > "$RHDH/configs/extra-files/securepipe-ca-bundle.pem"
umask 077
cat > "$RHDH/.env" <<ENV
BASE_URL=http://localhost:7007
NODE_TLS_REJECT_UNAUTHORIZED=1
SECUREPIPE_PORTAL=$HERE
GITLAB_TOKEN=$GITLAB_TOKEN
SONARQUBE_TOKEN=$SONARQUBE_TOKEN
K8S_TOKEN=$K8S_TOKEN
K8S_CA_DATA=$K8S_CA_DATA
PORTAL_JOIN_TOKEN=$(cat "$TOKF")
SEGMENT_WRITE_KEY=
PORTAL_JOIN_URL=http://$(docker network inspect lab -f "{{range .IPAM.Config}}{{.Gateway}}{{end}}"):18094
ENV
chmod 600 "$RHDH/.env"
say "wrote $RHDH/.env (600): GitLab, SonarQube (from Vault), read-only K8s token, join token ~/secrets/portal-join-token"
"$KUBECTL" apply -f "$HERE/k8s-portal-read.yaml" >/dev/null && say "K8s read-only extras applied (securepipe-portal-read)"
docker compose --project-directory "$RHDH" config -q && say "compose config OK"
