#!/usr/bin/env bash
# Ingress for the app on the K3s workers (80/443). Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.local/bin:$PATH"
CERTS="$HOME/lab-certs"
[ -f "$CERTS/app.lab.local.crt" ] ||
    mkcert -cert-file "$CERTS/app.lab.local.crt" -key-file "$CERTS/app.lab.local.key" app.lab.local >/dev/null 2>&1
kubectl apply -f k8s/ingress/traefik.yaml
kubectl -n securepipe-app create secret tls app-tls --cert="$CERTS/app.lab.local.crt" \
    --key="$CERTS/app.lab.local.key" --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f k8s/ingress/app.yaml
for _ in $(seq 1 60); do
    kubectl -n kube-system get daemonset traefik >/dev/null 2>&1 && break
    sleep 5
done
kubectl -n kube-system rollout status daemonset/traefik --timeout=240s
