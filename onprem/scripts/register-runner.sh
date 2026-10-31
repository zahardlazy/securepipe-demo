#!/usr/bin/env bash
# Task 1: gitlab-runner container on network lab + non-interactive registration. (v4)
# Token from ~/secrets/gitlab-runner-token (read by the shell, never printed).
# - tls-ca-file: INSIDE the runner container (config volume) - runner->GitLab TLS.
# - job-container CA mount: source must be a HOST path! The runner drives the
#   HOST dockerd via /var/run/docker.sock, so job containers are siblings and
#   bind-mount sources resolve on the host, not inside the runner container.
# - The volumes line must keep its 4-space indent to stay inside [runners.docker].
# NOTE: --tag-list / --run-untagged are NOT passed; stored server-side (UI token).
set -euo pipefail
SECRETS="$HOME/secrets"
TOKEN_FILE="$SECRETS/gitlab-runner-token"
CA_SRC="$HOME/lab-certs/lab-rootCA.pem"     # host path: /home/starfall/lab-certs/...
NAME=gitlab-runner
VOLS="volumes = [\"/cache\", \"$CA_SRC:/usr/local/share/ca-certificates/lab-rootCA.crt:ro\"]"

[ -r "$TOKEN_FILE" ] || { echo "ERROR: $TOKEN_FILE missing" >&2; exit 1; }
[ -r "$CA_SRC" ] || { echo "ERROR: $CA_SRC missing" >&2; exit 1; }

echo "--- 1. pull image ---"
docker pull -q gitlab/gitlab-runner:latest >/dev/null

echo "--- 2. container (idempotent) ---"
if ! docker ps -a --format '{{.Names}}' | grep -qx "$NAME"; then
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    docker run -d --name "$NAME" --restart unless-stopped \
        --network lab \
        -v lab-runner-config:/etc/gitlab-runner \
        -v /var/run/docker.sock:/var/run/docker.sock \
        gitlab/gitlab-runner:latest >/dev/null
    echo "container started"
else
    echo "container already present"
fi

echo "--- 3. CA into the config volume (for the runner's own TLS) ---"
docker exec "$NAME" mkdir -p /etc/gitlab-runner/certs
docker cp "$CA_SRC" "$NAME:/etc/gitlab-runner/certs/lab-rootCA.pem"
docker exec "$NAME" chmod 644 /etc/gitlab-runner/certs/lab-rootCA.pem

echo "--- 4. register (non-interactive; token from file, never printed) ---"
if docker exec "$NAME" grep -q '^\[\[runners\]\]' /etc/gitlab-runner/config.toml 2>/dev/null; then
    echo "already registered"
else
    docker exec "$NAME" gitlab-runner register --non-interactive \
        --url https://gitlab.lab.local \
        --token "$(cat "$TOKEN_FILE")" \
        --executor docker \
        --docker-image alpine:3.20 \
        --docker-network-mode lab \
        --docker-privileged=false \
        --docker-volumes /cache \
        --docker-volumes "$CA_SRC:/usr/local/share/ca-certificates/lab-rootCA.crt:ro" \
        --tls-ca-file /etc/gitlab-runner/certs/lab-rootCA.pem >/dev/null
    echo "registered"
fi

echo "--- 5. ensure job-container CA mount is in config (idempotent, keeps indent) ---"
if ! docker exec "$NAME" grep -q '/lab-certs/lab-rootCA.pem:/usr/local/share/ca-certificates/lab-rootCA.crt:ro' /etc/gitlab-runner/config.toml; then
    docker exec "$NAME" sed -i "s|^[[:space:]]*volumes = .*|    $VOLS|" /etc/gitlab-runner/config.toml
fi
docker exec "$NAME" grep -q '    volumes = .*lab-rootCA.crt:ro' /etc/gitlab-runner/config.toml \
    || { echo "ERROR: job-container CA mount missing from config.toml" >&2; exit 1; }
echo "job containers will mount the lab CA (host path) at /usr/local/share/ca-certificates/lab-rootCA.crt"

echo "--- 6. restart + verify ---"
docker restart "$NAME" >/dev/null
sleep 5
docker exec "$NAME" gitlab-runner verify 2>&1 | tail -n 2

echo "--- 7. sanitized config excerpt (no secrets) ---"
docker exec "$NAME" grep -E 'network_mode|privileged|tls-ca-file|image =|executor|url|volumes' /etc/gitlab-runner/config.toml
echo RUNNER-REGISTER-DONE
