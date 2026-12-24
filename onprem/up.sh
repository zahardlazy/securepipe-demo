#!/usr/bin/env bash
# onprem/up.sh - ensure the lab network, start all compose services AND the k3d
# cluster, then wait for health (compose healthchecks + Kyverno pods Ready).
# Manages: onprem/compose/compose.yaml (edge, gitlab, vault),
# ~/harbor/docker-compose.yml (harbor, if installed), k3d cluster securepipe.
set -euo pipefail
cd "$(dirname "$0")"

docker network inspect lab >/dev/null 2>&1 || docker network create lab

# edge is the single 443 entry point and nginx exits if any ssl_certificate is
# missing, so the leaf certs must exist before anything is started.
NEED_CERTS=0
for h in gitlab.lab.local vault.lab.local harbor.lab.local defectdojo.lab.local sonarqube.lab.local; do
    [ -f "$HOME/lab-certs/$h.crt" ] || NEED_CERTS=1
done
if [ "$NEED_CERTS" = 1 ]; then
    echo "regenerating lab certs"
    bash certs/make-certs.sh >/dev/null
fi

docker compose --env-file .env -f compose/compose.yaml up -d

# edge is quick; gitlab first boot can take several minutes; vault passes health even when sealed
SERVICES="edge gitlab vault gitlab-runner"
for s in $SERVICES; do
    printf 'waiting for %s: ' "$s"
    i=0
    while :; do
        st="$(docker inspect --format '{{.State.Health.Status}}' "$s" 2>/dev/null || echo starting)"
        [ "$st" = healthy ] && break
        i=$((i+1))
        if [ "$i" -gt 150 ]; then echo "TIMEOUT waiting for $s (state=$st)" >&2; exit 1; fi
        sleep 4
    done
    echo healthy
done

# Vault reports healthy even when sealed - unseal it here so pipelines work
# right after up.sh (vault-unseal.sh reads the key from ~/secrets, prints nothing secret)
printf 'vault seal status: '
if curl -sS --cacert "$HOME/lab-certs/lab-rootCA.pem" https://vault.lab.local/v1/sys/health | grep -q '"sealed":false'; then
    echo "already unsealed"
else
    ./vault-unseal.sh
fi
# keep the Vault audit log bounded (rotates past 32 MB, keeps one old file); never stops the lab
./vault/rotate-audit.sh || echo "WARN: vault audit log not rotated - see onprem/vault/rotate-audit.sh"

# SonarQube Community Build runs as a separate Compose project. Bootstrap is
# idempotent and stores only the scanner token in Vault; local secrets stay in
# onprem/sonarqube/.env (gitignored).
if [ -f sonarqube/compose.yaml ]; then
    bash scripts/sonarqube-init.sh || echo "WARN: sonarqube-init failed - sonar.lab.local will stay down, rest of lab unaffected"
fi

# harbor (installed at ~/harbor by onprem/scripts/task3-harbor-setup.sh)
HARBOR_COMPOSE="$HOME/harbor/docker-compose.yml"
if [ -f "$HARBOR_COMPOSE" ]; then
    # Every Harbor service logs to tcp://localhost:1514 (harbor-log). If harbor-log
    # is not listening yet, the dependents fail at container-create time with
    # "failed to initialize logging driver" and restart=always does not recover
    # them, so bring the log container up first and take a second pass.
    docker compose -f "$HARBOR_COMPOSE" up -d log
    i=0
    until [ "$(docker inspect --format '{{.State.Health.Status}}' harbor-log 2>/dev/null || echo starting)" = healthy ]; do
        i=$((i+1)); [ $i -gt 30 ] && { echo "TIMEOUT waiting for harbor-log" >&2; exit 1; }
        sleep 2
    done
    docker compose -f "$HARBOR_COMPOSE" up -d
    sleep 10
    docker compose -f "$HARBOR_COMPOSE" up -d
    PROXY="$(docker ps --format '{{.Names}}' | grep -E '(^|-)(nginx|proxy)' | head -1)"
    if [ -n "$PROXY" ]; then
        docker inspect "$PROXY" --format '{{json .NetworkSettings.Networks}}' | grep -q '"lab"' || docker network connect --alias harbor lab "$PROXY"
    fi
    printf 'waiting for harbor: '
    i=0
    until curl -sf --cacert "$HOME/lab-certs/lab-rootCA.pem" https://harbor.lab.local/api/v2.0/health >/dev/null 2>&1; do
        i=$((i+1)); [ $i -gt 90 ] && { echo TIMEOUT >&2; exit 1; }
        sleep 5
    done
    echo healthy
fi

# k3d cluster securepipe: start node + load balancer, wait for Kyverno pods Ready
KUBECTL="$HOME/.local/bin/kubectl"
if docker ps -a --format '{{.Names}}' | grep -q '^k3d-securepipe-server-0$'; then
    docker start k3d-securepipe-server-0 k3d-securepipe-serverlb >/dev/null
    bash scripts/task1-k3d-agents.sh
    # A hard WSL VM stop leaves pod objects stuck in Unknown/Pending and the
    # kubelet will not recreate them until the stale objects are deleted.
    "$KUBECTL" delete pod -A --field-selector=status.phase!=Running --wait=false >/dev/null 2>&1 || true
    sleep 10
    printf 'waiting for nodes: '
    # only the nodes of this machine: machine 2 (sp-node-*) may be switched off
    LOCAL_NODES=$("$KUBECTL" get node -o name | grep '^node/k3d-')
    # shellcheck disable=SC2086
    "$KUBECTL" wait --for=condition=Ready $LOCAL_NODES --timeout=180s >/dev/null
    echo ready
    "$KUBECTL" get node --no-headers | awk '$1 !~ /^k3d-/ && $2 ~ /NotReady/ {print "note: " $1 " is NotReady (other machine off?)"}'
    # Pods on a worker that was killed can keep phase=Running with STATUS
    # Unknown, which the field selector above misses. Now that the nodes are
    # back, remove those too so their controllers create fresh ones.
    sleep 15
    "$KUBECTL" get pod -A --no-headers 2>/dev/null | awk '$4=="Unknown"{print $1, $2}' |
        while read -r ns pod; do
            "$KUBECTL" delete pod -n "$ns" "$pod" --force --grace-period=0 >/dev/null 2>&1 || true
        done
    printf 'waiting for kyverno pods: '
    "$KUBECTL" wait --for=condition=Ready pod -l app.kubernetes.io/instance=kyverno -n kyverno --timeout=180s >/dev/null
    echo ready
    # The reports controller can scan before Harbor is reachable after a cold boot.
    # Restart it only after the registry is healthy so PolicyReports are regenerated
    # against the real signed referrers instead of retaining stale failures.
    "$KUBECTL" -n kyverno rollout restart deployment/kyverno-reports-controller >/dev/null
    "$KUBECTL" -n kyverno rollout status deployment/kyverno-reports-controller --timeout=180s >/dev/null
    echo "k3d cluster securepipe is up (kyverno pods Ready, reports refreshed)"
else
    echo "k3d cluster securepipe not found - skipping (create it with onprem/scripts/task1-k3d.sh)"
fi

# The portal (with its join service) and the read-only GUIs it links to die with every
# WSL restart; bring them back too. Needs the first-time setup: portal/portal.sh up.
if [ -d "$HOME/rhdh-local" ]; then
    bash demo/start-gui.sh || echo "WARN: Headlamp / Policy Reporter / app links are down, portal operations unaffected" >&2
    bash portal/portal.sh up || echo "WARN: the portal is down, the platform is unaffected" >&2
fi

# Operations console (http://127.0.0.1:18095) and metrics (Grafana, http://localhost:3000).
# First-time setup: console/start.sh start, monitoring/monitoring.sh up.
if [ -f "$HOME/.securepipe-console/env" ]; then
    bash console/start.sh start || echo "WARN: the operations console is down, the platform is unaffected" >&2
fi
if [ -d "$HOME/.securepipe-monitoring" ]; then
    bash monitoring/monitoring.sh up || echo "WARN: the metrics dashboard is down, the platform is unaffected" >&2
fi

echo "lab stack is up and healthy"
