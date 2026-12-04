#!/usr/bin/env bash
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
ADMIN_PASS=$(cat "$HOME/secrets/harbor-admin-password")
ROBOT_NAME='robot$securepipe+ci'
ROBOT_SECRET=$(cat "$HOME/secrets/harbor-robot-securepipe-ci.secret")
DIND="harbor-immutability-test-dind"
CI_TAG="deadbeef-proof"
DEMO_TAG="task-immutable-proof"
BASE="harbor.lab.local/securepipe/app"
cleanup() {
    curl -sS --cacert "$CA" -u "admin:$ADMIN_PASS" -X DELETE \
        "https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/app/artifacts/$DEMO_TAG" \
        -o /dev/null || true
    docker rm -f "$DIND" >/dev/null 2>&1 || true
}
trap cleanup EXIT

rule=$(curl -sS --cacert "$CA" -u "admin:$ADMIN_PASS" \
    'https://harbor.lab.local/api/v2.0/projects/securepipe/immutabletagrules?page_size=100')
printf '%s' "$rule" | python3 -c '
import json,sys
rules=json.load(sys.stdin)
ok=any(r.get("action")=="immutable" and not r.get("disabled",False)
       and any(t.get("pattern")=="????????-*" for t in r.get("tag_selectors",[]))
       for r in rules)
print("CI-tag immutable rule:",ok)
sys.exit(0 if ok else 1)
'

docker run -d --rm --name "$DIND" --privileged --network lab \
    -v "$CA:/etc/docker/certs.d/harbor.lab.local/ca.crt:ro" \
    -v "$CA:/usr/local/share/ca-certificates/lab-rootCA.crt:ro" \
    docker:27-dind >/dev/null
for _ in $(seq 1 60); do
    docker exec "$DIND" docker info >/dev/null 2>&1 && break
    sleep 2
done
docker exec "$DIND" update-ca-certificates >/dev/null
printf '%s' "$ROBOT_SECRET" | docker exec -i "$DIND" docker login --password-stdin -u "$ROBOT_NAME" harbor.lab.local >/dev/null 2>&1
docker exec "$DIND" docker pull busybox:1.36.1 >/dev/null
docker exec "$DIND" docker pull alpine:3.20 >/dev/null

push_new() {
    local image="$1" tag="$2"
    docker exec "$DIND" docker tag "$image" "$BASE:$tag" >/dev/null
    docker exec "$DIND" docker push "$BASE:$tag" >/dev/null 2>&1
}
if ! curl -fsS --cacert "$CA" -u "admin:$ADMIN_PASS" \
    "https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/app/artifacts/$CI_TAG" >/dev/null; then
    push_new busybox:1.36.1 "$CI_TAG"
fi
push_new alpine:3.20 "$CI_TAG" && { echo "FAIL: CI tag repoint accepted"; exit 1; } || true
echo "PASS: CI tag repoint rejected"

curl -sS --cacert "$CA" -u "admin:$ADMIN_PASS" -X DELETE \
    "https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/app/artifacts/$DEMO_TAG" \
    -o /dev/null || true
push_new busybox:1.36.1 "$DEMO_TAG"
push_new alpine:3.20 "$DEMO_TAG" || { echo "FAIL: demo tag repoint rejected"; exit 1; }
echo "PASS: demo tag remains mutable for cleanup"
