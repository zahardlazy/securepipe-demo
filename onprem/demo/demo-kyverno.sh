#!/usr/bin/env bash
# Task 3 demo: Kyverno admission control - PASS/FAIL per case.
# Case 1: signed image@digest from the latest main pipeline -> ALLOWED in securepipe-app
# Case 2: unsigned image pushed by hand to harbor.lab.local/securepipe/ -> DENIED
# Case 3: a tag repointed to an unsigned digest -> DENIED
# Case 4: an image from docker.io -> DENIED
# Output saved to onprem/docs/task3-kyverno-proof.txt. Secrets are never printed.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
KUBECTL="$HOME/.local/bin/kubectl"
NS="securepipe-app"
DIND="task3-demo-dind"
ROBOT_NAME='robot$securepipe+ci'
OUT="$(cd "$(dirname "$0")/../docs" && pwd)/task3-kyverno-proof.txt"
PASS=0; FAIL=0

log(){ echo "$@" | tee -a "$OUT"; }
result(){ if [ "$1" = pass ]; then PASS=$((PASS+1)); log "PASS: $2"; else FAIL=$((FAIL+1)); log "FAIL: $2"; fi; }
cleanup(){ docker rm -f "$DIND" >/dev/null 2>&1 || true; }
trap cleanup EXIT

: > "$OUT"
log "=== Kyverno admission demo $(date -u +%FT%TZ) ==="
log "cluster: k3d securepipe, namespace $NS, policies in Enforce mode"

# --- resolve signed image@digest from the latest successful main pipeline ---
read -r PAT < "$SECRETS/gitlab-pat" || true
BASE="https://gitlab.lab.local/api/v4/projects/1"
PIPE=$(curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "$BASE/pipelines?ref=main&per_page=10" | python3 -c "import json,sys;print(next((p['id'] for p in json.load(sys.stdin) if p['status']=='success'), ''))")
[ -n "$PIPE" ] || { log "FAIL: no successful main pipeline found"; exit 1; }
KJ=$(curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "$BASE/pipelines/$PIPE/jobs?per_page=50" | python3 -c "import json,sys;js=json.load(sys.stdin);print(next((j['id'] for j in js if j['name']=='kaniko-build'), ''))")
[ -n "$KJ" ] || { log "FAIL: kaniko-build job not found"; exit 1; }
DIGEST=$(curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "$BASE/jobs/$KJ/trace" | grep -o "IMAGE_DIGEST=sha256:[a-f0-9]*" | head -n 1 | cut -d= -f2)
[ -n "$DIGEST" ] || { log "FAIL: IMAGE_DIGEST not found in job trace"; exit 1; }
SIGNED="harbor.lab.local/securepipe/app@$DIGEST"
log "signed image under test: $SIGNED (pipeline $PIPE)"

# --- CASE 1: signed image@digest ALLOWED ---
log ""
log "--- Case 1: signed image@digest (latest main pipeline) in namespace $NS ---"
"$KUBECTL" -n "$NS" delete pod task3-signed --ignore-not-found >/dev/null 2>&1 || true
if out=$("$KUBECTL" -n "$NS" run task3-signed --image="$SIGNED" 2>&1); then
  if "$KUBECTL" -n "$NS" wait --for=condition=Ready pod/task3-signed --timeout=240s >/dev/null 2>&1 \
     || [ "$("$KUBECTL" -n "$NS" get pod task3-signed -o jsonpath='{.status.phase}')" = "Running" ]; then
    result pass "Case 1: pod task3-signed admitted and Running with the signed image@digest"
  else
    result fail "Case 1: pod admitted but not Running (phase=$("$KUBECTL" -n "$NS" get pod task3-signed -o jsonpath='{.status.phase}'))"
  fi
else
  result fail "Case 1: admission denied the SIGNED image - $out"
fi

# --- throwaway docker-in-docker on the lab network for manual pushes ---
docker run -d --rm --name "$DIND" --privileged --network lab \
  -v "$CA:/etc/docker/certs.d/harbor.lab.local/ca.crt:ro" \
  -v "$CA:/usr/local/share/ca-certificates/lab-rootCA.crt:ro" \
  docker:27-dind >/dev/null
i=0
until docker exec "$DIND" docker info >/dev/null 2>&1; do
  i=$((i+1)); [ "$i" -gt 60 ] && { log "FAIL: inner dockerd not ready"; exit 1; }
  sleep 2
done
docker exec "$DIND" update-ca-certificates >/dev/null
docker exec -i "$DIND" docker login --password-stdin -u "$ROBOT_NAME" harbor.lab.local < "$SECRETS/harbor-robot-securepipe-ci.secret" >/dev/null
docker exec "$DIND" docker pull busybox:1.36.1 >/dev/null
HUB_DIGEST=$(docker exec "$DIND" docker image inspect busybox:1.36.1 --format '{{index .RepoDigests 0}}' | cut -d@ -f2)
UNSIGNED="harbor.lab.local/securepipe/task3-unsigned:test"
REPOINT_TAG="harbor.lab.local/securepipe/app:task3-repoint"

# --- CASE 2: unsigned image pushed by hand -> DENIED ---
log ""
log "--- Case 2: unsigned image pushed by hand to harbor.lab.local/securepipe/ ---"
docker exec "$DIND" docker tag busybox:1.36.1 "$UNSIGNED"
docker exec "$DIND" docker push "$UNSIGNED" >/dev/null
log "pushed unsigned: $UNSIGNED (source digest $HUB_DIGEST)"
out=$("$KUBECTL" -n "$NS" run task3-unsigned --image="$UNSIGNED" 2>&1) || true
log "kubectl output: $out"
if ! "$KUBECTL" -n "$NS" get pod task3-unsigned >/dev/null 2>&1 \
   && echo "$out" | grep -qiE "denied|blocked due to the following policies"; then
  result pass "Case 2: unsigned image DENIED at admission (verify-securepipe-images)"
else
  result fail "Case 2: unsigned image was NOT denied"
fi

# --- CASE 3: immutable CI tag prevents repoint to an unsigned digest ---
log ""
log "--- Case 3: Harbor immutable CI tag blocks repoint ---"
read -r HARBOR_PASS < "$SECRETS/harbor-admin-password"
proof=$(curl -sS --cacert "$CA" -u "admin:$HARBOR_PASS" \
  'https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/app/artifacts?page_size=100&with_tag=true' |
  python3 -c 'import json,re,sys; arts=json.load(sys.stdin); rows=[(t["name"],a["digest"]) for a in arts for t in (a.get("tags") or []) if re.match(r"^.{8}-.+",t["name"])]; print(rows[-1][0],rows[-1][1]) if rows else sys.exit(1)')
PROOF_TAG=${proof%% *}
before=${proof#* }
REPOINT_TAG="harbor.lab.local/securepipe/app:$PROOF_TAG"
log "testing existing immutable CI tag $PROOF_TAG (digest $before)"
docker exec "$DIND" docker tag busybox:1.36.1 "$REPOINT_TAG"
set +e
repoint_out=$(docker exec "$DIND" docker push "$REPOINT_TAG" 2>&1)
repoint_rc=$?
set -e
log "repoint push exit: $repoint_rc"
printf '%s\n' "$repoint_out" | tail -5 | while read -r line; do log "  $line"; done
after=$(curl -sS --cacert "$CA" -u "admin:$HARBOR_PASS" \
  "https://harbor.lab.local/api/v2.0/projects/securepipe/repositories/app/artifacts/$PROOF_TAG" |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])')
if [ "$repoint_rc" -ne 0 ] && [ "$before" = "$after" ]; then
  result pass "Case 3: Harbor immutable rule rejected CI tag repoint; digest remained $after"
else
  result fail "Case 3: immutable CI tag did not block repoint (exit=$repoint_rc, before=$before, after=$after)"
fi

# --- CASE 4: image from docker.io -> DENIED ---
log ""
log "--- Case 4: image from docker.io ---"
DOCKERIO="docker.io/library/busybox@$HUB_DIGEST"
out=$("$KUBECTL" -n "$NS" run task3-dockerio --image="$DOCKERIO" 2>&1) || true
log "kubectl output: $out"
if ! "$KUBECTL" -n "$NS" get pod task3-dockerio >/dev/null 2>&1 \
   && echo "$out" | grep -qiE "denied|blocked due to the following policies"; then
  result pass "Case 4: docker.io image DENIED at admission (restrict-image-registries-securepipe-app)"
else
  result fail "Case 4: docker.io image was NOT denied"
fi

# --- CASES 5 and 6: correctly signed, but the scan evidence says no ---
ATT=$(mktemp -d)
DOCKER_CONFIG=$ATT SSL_CERT_FILE=$CA cosign login harbor.lab.local -u "$ROBOT_NAME" --password-stdin \
  < "$SECRETS/harbor-robot-securepipe-ci.secret" >/dev/null 2>&1
DOCKER_CONFIG=$ATT cosign signing-config create --out "$ATT/signing.json" >/dev/null 2>&1
vcosign() {
  DOCKER_CONFIG=$ATT SSL_CERT_FILE=$CA VAULT_ADDR=https://vault.lab.local VAULT_CACERT=$CA \
    VAULT_TOKEN="$(cat "$SECRETS/vault-root-token")" cosign "$@" >/dev/null 2>&1
}
signed_test_image() { # <label> -> prints repo@digest of a fresh, signed image with SBOM and provenance
  local ref="harbor.lab.local/securepipe/task3-unsigned:$1-$$" digest
  printf 'FROM busybox:1.36.1\nLABEL case="%s-%s"\n' "$1" "$(date +%s%N)" |
    docker exec -i "$DIND" docker build -q -t "$ref" - >/dev/null
  digest=$(docker exec "$DIND" docker push "$ref" | grep -o 'sha256:[a-f0-9]\{64\}' | tail -1)
  ref="harbor.lab.local/securepipe/task3-unsigned@$digest"
  printf '{"bomFormat":"CycloneDX","specVersion":"1.5","version":1}' > "$ATT/sbom.json"
  printf '{"buildDefinition":{"buildType":"https://securepipe.lab/test","externalParameters":{}},"runDetails":{"builder":{"id":"https://securepipe.lab/test"}}}' > "$ATT/prov.json"
  vcosign sign --signing-config "$ATT/signing.json" --key hashivault://cosign --yes "$ref"
  vcosign attest --signing-config "$ATT/signing.json" --predicate "$ATT/sbom.json" --type cyclonedx --key hashivault://cosign --yes "$ref"
  vcosign attest --signing-config "$ATT/signing.json" --predicate "$ATT/prov.json" --type slsaprovenance1 --key hashivault://cosign --yes "$ref"
  echo "$ref"
}
expect_denied() { # <case> <pod> <image> <what>
  log "image: $3"
  out=$("$KUBECTL" -n "$NS" run "$2" --image="$3" 2>&1) || true
  log "kubectl output: $out"
  if ! "$KUBECTL" -n "$NS" get pod "$2" >/dev/null 2>&1 && echo "$out" | grep -q 'verify-securepipe-images'; then
    result pass "Case $1: $4 DENIED at admission"
  else
    result fail "Case $1: $4 was NOT denied"
  fi
}

log ""
log "--- Case 5: signed image whose scan summary reports a CRITICAL vulnerability ---"
IMG=$(signed_test_image critical)
printf '{"scanner":"trivy","version":"test","critical":2,"high":0}' > "$ATT/vuln.json"
vcosign attest --signing-config "$ATT/signing.json" --predicate "$ATT/vuln.json" \
  --type https://securepipe.lab/attestations/vuln-summary/v1 --key hashivault://cosign --yes "$IMG"
expect_denied 5 task3-critical "$IMG" "image with a CRITICAL vulnerability"

log ""
log "--- Case 6: signed image without any scan summary ---"
IMG=$(signed_test_image noscan)
expect_denied 6 task3-noscan "$IMG" "image without a scan attestation"
rm -rf "$ATT"

# --- cleanup: test pods and test images ---
log ""
log "--- Cleanup ---"
"$KUBECTL" -n "$NS" delete pod task3-signed task3-unsigned task3-repoint task3-dockerio task3-critical task3-noscan --ignore-not-found >/dev/null 2>&1 || true
log "test pods deleted (remaining in ns: $("$KUBECTL" -n "$NS" get pods --no-headers 2>/dev/null | wc -l))"
read -r HARBOR_PASS < "$SECRETS/harbor-admin-password" || true
for API_DEL in "projects/securepipe/repositories/task3-unsigned"; do
  code=$(curl -sS --cacert "$CA" -o /dev/null -w '%{http_code}' -X DELETE \
    -u "admin:$HARBOR_PASS" "https://harbor.lab.local/api/v2.0/$API_DEL")
  log "harbor delete $API_DEL -> HTTP $code"
done

log ""
log "=== RESULT: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
