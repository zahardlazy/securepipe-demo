#!/usr/bin/env bash
# Task 3 setup: install Harbor (online installer) behind edge on the lab network.
# v3: complete harbor.yml (all keys prepare requires), chown prepare output via
#     alpine container (prepare runs as root), remove proxy ports entirely.
# Secrets (admin + db passwords) live ONLY in ~/secrets (chmod 600) and
# ~/harbor/harbor.yml (outside the repo). Harbor publishes NO host ports.
set -euo pipefail

HARBOR_DIR="$HOME/harbor"
DATA_DIR="$HOME/harbor-data"
SECRETS="$HOME/secrets"
EDGE_CONF="$HOME/securepipe-demo/onprem/compose/edge/nginx.conf"
CERT="$HOME/lab-certs/lab-rootCA.pem"

mkdir -p "$SECRETS" "$DATA_DIR"
chmod 700 "$SECRETS" 2>/dev/null || true

# 1. latest release tag (redirect header, no API rate limits)
VER="$(curl -fsSI https://github.com/goharbor/harbor/releases/latest | tr -d '\r' | grep -i '^location:' | grep -o 'tag/[^[:space:]]*' | cut -d/ -f2)"
echo "latest harbor release: $VER"
case "$VER" in v[0-9]*) ;; *) echo "ERROR: could not detect latest harbor release" >&2; exit 1;; esac

# 2. download + extract (idempotent)
TGZ="$HOME/harbor-online-installer-$VER.tgz"
if [ ! -d "$HARBOR_DIR" ]; then
    [ -f "$TGZ" ] || curl -fSL -o "$TGZ" "https://github.com/goharbor/harbor/releases/download/$VER/harbor-online-installer-$VER.tgz"
    tar xzf "$TGZ" -C "$HOME"
fi
cd "$HARBOR_DIR"

# 3. admin + db passwords (generate once, keep in ~/secrets)
if [ ! -s "$SECRETS/harbor-admin-password" ]; then ( umask 077; openssl rand -hex 16 > "$SECRETS/harbor-admin-password" ); fi
if [ ! -s "$SECRETS/harbor-db-password" ]; then ( umask 077; openssl rand -hex 16 > "$SECRETS/harbor-db-password" ); fi
chmod 600 "$SECRETS/harbor-admin-password" "$SECRETS/harbor-db-password"

# 4. harbor.yml (contains passwords; lives outside the repo; all keys required by prepare)
( umask 077; cat > harbor.yml <<EOF
hostname: harbor.lab.local
external_url: https://harbor.lab.local

http:
  port: 8180

harbor_admin_password: $(cat "$SECRETS/harbor-admin-password")

database:
  password: $(cat "$SECRETS/harbor-db-password")

data_volume: $DATA_DIR

jobservice:
  max_job_workers: 10
  max_job_duration_hours: 24
  job_loggers:
    - STD_OUTPUT
    - FILE
  logger_sweeper_duration: 14

notification:
  webhook_job_max_retry: 3
  webhook_job_http_client_timeout: 3

log:
  level: info
  local:
    rotate_count: 50
    rotate_size: 200M
    location: /var/log/harbor
EOF
)

# 5. prepare (generates docker-compose.yml + configs; its container runs as root)
./prepare

# 5.5 make the generated files writable by the lab user (no sudo needed: root container)
docker run --rm -v /home/starfall/harbor:/h alpine:3 chown -R 1000:1000 /h

# 6. publish NO host port: empty the proxy ports list and drop the mapping
cat > fix-ports.sed <<'SEDEOF'
s/^    ports:$/    ports: []   # edge is the only entry point/
/^ *- *8180:8080/d
SEDEOF
sed -i -f fix-ports.sed docker-compose.yml
rm fix-ports.sed
if grep -q -- 8180:8080 docker-compose.yml; then echo "ERROR: port mapping still present" >&2; exit 1; fi
docker compose -f docker-compose.yml config --quiet

# 7. point edge at the harbor proxy container port and restart edge
cat > fix-edge.sed <<'SEDEOF'
s|http://harbor;|http://harbor:8080;|
SEDEOF
sed -i -f fix-edge.sed "$EDGE_CONF"
rm fix-edge.sed
docker restart edge >/dev/null
echo "edge restarted (harbor route -> http://harbor:8080)"

# 8. start harbor (pulls goharbor images on first run)
docker compose -f docker-compose.yml up -d

# 9. attach the proxy container to lab with alias harbor (idempotent)
PROXY="$(docker ps --format '{{.Names}}' | grep -E '(^|-)proxy(-[0-9]+)?$' | head -1)"
[ -n "$PROXY" ] || { echo "ERROR: harbor proxy container not found" >&2; exit 1; }
docker inspect "$PROXY" --format '{{json .NetworkSettings.Networks}}' | grep -q '"lab"' || docker network connect --alias harbor lab "$PROXY"
echo "proxy container $PROXY attached to lab as alias harbor"

# 10. wait for core health through edge
printf 'waiting for harbor: '
i=0
until curl -sf --cacert "$CERT" https://harbor.lab.local/api/v2.0/health >/dev/null 2>&1; do
    i=$((i+1)); [ $i -gt 120 ] && { echo "TIMEOUT waiting for harbor health" >&2; exit 1; }
    sleep 5
done
echo healthy
echo TASK3-SETUP-DONE
