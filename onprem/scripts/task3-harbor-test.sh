#!/usr/bin/env bash
# Task 3 acceptance: docker login/push/pull against harbor.lab.local from a
# container on the lab network, with the lab CA trusted (NO --insecure, NO -k).
# Uses a throwaway docker-in-docker container (privileged), removed afterwards.
set -euo pipefail
SECRETS="$HOME/secrets"
CERT_DIR="$HOME/lab-certs"
ROBOT_NAME='robot$securepipe+ci'
DIND="p03-dind"
TESTIMG="harbor.lab.local/securepipe/task3-test:smoke"

cleanup() { docker rm -f "$DIND" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "--- 1. throwaway docker-in-docker on lab, CA trusted (daemon via certs.d + client via system store) ---"
docker run -d --rm --name "$DIND" --privileged --network lab \
    -v "$CERT_DIR/lab-rootCA.pem:/etc/docker/certs.d/harbor.lab.local/ca.crt:ro" \
    -v "$CERT_DIR/lab-rootCA.pem:/usr/local/share/ca-certificates/lab-rootCA.crt:ro" \
    docker:27-dind >/dev/null

# wait for inner dockerd
i=0
until docker exec "$DIND" docker info >/dev/null 2>&1; do
    i=$((i+1)); [ "$i" -gt 45 ] && { echo "TIMEOUT: inner dockerd not ready" >&2; exit 1; }
    sleep 2
done
docker exec "$DIND" update-ca-certificates >/dev/null
echo "dind ready"

echo "--- 2. docker login (robot secret via stdin, never printed) ---"
docker exec -i "$DIND" docker login --password-stdin -u "$ROBOT_NAME" harbor.lab.local < "$SECRETS/harbor-robot-securepipe-ci.secret"

echo "--- 3. pull / retag / push to harbor (through edge, TLS with lab CA) ---"
docker exec "$DIND" docker pull busybox:latest >/dev/null
docker exec "$DIND" docker tag busybox:latest "$TESTIMG"
docker exec "$DIND" docker push "$TESTIMG" | tail -1

echo "--- 4. remove local copies and pull back from harbor ---"
docker exec "$DIND" docker rmi "$TESTIMG" busybox:latest >/dev/null
docker exec "$DIND" docker pull "$TESTIMG" | tail -1

echo "--- 5. verify the image is present locally after pull-back ---"
docker exec "$DIND" docker image inspect "$TESTIMG" >/dev/null && echo "image present after pull-back"

echo "TASK3-HARBOR-TEST-PASSED"
