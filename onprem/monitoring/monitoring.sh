#!/usr/bin/env bash
# onprem/monitoring/monitoring.sh - up | down | status for the operations console
# (Grafana http://localhost:3000). State and credentials: ~/.securepipe-monitoring (700).
set -euo pipefail
cd "$(dirname "$0")"
export STATE=$HOME/.securepipe-monitoring UID_GID="$(id -u):$(id -g)"
KUBECTL=${KUBECTL:-$HOME/.local/bin/kubectl}
CA=$HOME/lab-certs/lab-rootCA.pem
DASH_ENV=${DASH_ENV:-$PWD/../dashboard/.env}
[ -f "$DASH_ENV" ] || DASH_ENV=$HOME/securepipe-demo/onprem/dashboard/.env   # running from a worktree
say() { printf '[monitoring] %s\n' "$*" >&2; }
setup() {
    umask 077
    mkdir -p "$STATE/prometheus" "$STATE/grafana"
    "$KUBECTL" apply -f k8s-monitoring.yaml >/dev/null
    for _ in $(seq 1 20); do
        "$KUBECTL" -n securepipe-monitoring get secret monitoring-token -o jsonpath='{.data.token}' | base64 -d > "$STATE/k8s-token"
        [ -s "$STATE/k8s-token" ] && break; sleep 1
    done
    { cat "$CA"; "$KUBECTL" config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d; } > "$STATE/ca-bundle.pem"
    # public roots (plugin download) plus the lab CA
    cat /etc/ssl/certs/ca-certificates.crt "$CA" > "$STATE/ca-public.pem"
    chmod 644 "$STATE/ca-bundle.pem" "$STATE/ca-public.pem"
    envget() { grep -E "^$1=" "$DASH_ENV" | head -1 | cut -d= -f2-; }
    ../portal/gitlab-oauth.sh console "SecurePipe Operations" http://localhost:3000/login/gitlab "openid profile email"
    local pwf=$HOME/secrets/grafana-admin-password
    [ -s "$pwf" ] || python3 -c 'import secrets; print(secrets.token_urlsafe(24))' > "$pwf"
    cat > "$STATE/grafana.env" <<ENV
GF_SECURITY_ADMIN_PASSWORD=$(cat "$pwf")
GITLAB_TOKEN=$(envget GITLAB_TOKEN)
HARBOR_USER='$(envget HARBOR_USER)'
HARBOR_SECRET='$(envget HARBOR_SECRET)'
K8S_TOKEN=$(cat "$STATE/k8s-token")
GF_AUTH_GITLAB_CLIENT_ID=$(cat "$HOME/secrets/gitlab-oauth-console-client-id")
GF_AUTH_GITLAB_CLIENT_SECRET=$(cat "$HOME/secrets/gitlab-oauth-console-client-secret")
ENV
}
case "${1:-up}" in
    up) setup; python3 gen_dashboards.py; docker compose up -d --wait; say "READY: http://localhost:3000" ;;
    down) docker compose down ;;
    status) docker compose ps ;;
    *) echo "usage: $0 up|down|status" >&2; exit 2 ;;
esac
