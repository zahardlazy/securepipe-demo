#!/usr/bin/env bash
# Demo: verify the latest green main image - signature via Vault transit plus
# both attestations (cyclonedx SBOM, slsaprovenance1) via the exported public
# key. Prints PASS/FAIL per check. Secrets are never printed.
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
read -r PAT < ~/secrets/gitlab-pat
BASE="https://gitlab.lab.local/api/v4/projects/1"
CS="$HOME/.local/bin/cosign"
PIPE=$(curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "$BASE/pipelines?ref=main&per_page=10" | python3 -c "import json,sys;print(next((p['id'] for p in json.load(sys.stdin) if p['status']=='success'), ''))")
[ -n "$PIPE" ] || { echo "FAIL: no successful main pipeline"; exit 1; }
KJ=$(curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "$BASE/pipelines/$PIPE/jobs?per_page=50" | python3 -c "import json,sys;js=json.load(sys.stdin);print(next((j['id'] for j in js if j['name']=='kaniko-build'), ''))")
[ -n "$KJ" ] || { echo "FAIL: kaniko-build job not found"; exit 1; }
DIGEST=$(curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "$BASE/jobs/$KJ/trace" | grep -o "IMAGE_DIGEST=sha256:[a-f0-9]*" | head -n 1 | cut -d= -f2)
[ -n "$DIGEST" ] || { echo "FAIL: digest not found"; exit 1; }
IMAGE="harbor.lab.local/securepipe/app@${DIGEST}"
echo "image: $IMAGE (pipeline $PIPE)"
if [ ! -x "$CS" ]; then
  mkdir -p "$HOME/.local/bin"
  curl -fsSLo /tmp/cosign-demo https://github.com/sigstore/cosign/releases/download/v3.1.4/cosign-linux-amd64
  curl -fsSLo /tmp/cosign-cs.txt https://github.com/sigstore/cosign/releases/download/v3.1.4/cosign_checksums.txt
  grep " cosign-linux-amd64$" /tmp/cosign-cs.txt | (cd /tmp && sha256sum -c -)
  mv /tmp/cosign-demo "$CS" && chmod +x "$CS"
fi
"$CS" version >/dev/null 2>&1 || { echo "FAIL: cosign not runnable"; exit 1; }
read -r VTOKEN < ~/secrets/vault-root-token
export VAULT_ADDR=https://vault.lab.local
export VAULT_TOKEN="$VTOKEN"
export VAULT_CACERT="$CA"
export SSL_CERT_FILE="$CA"
# Harbor registry auth (robot creds from Vault KV - same flow as the CI jobs)
curl -sS --cacert "$CA" -H "X-Vault-Token: $VAULT_TOKEN" https://vault.lab.local/v1/kv/data/ci/harbor > /tmp/demo-kv.json
HARBOR_USER=$(python3 -c 'import json;print(json.load(open("/tmp/demo-kv.json"))["data"]["data"]["robot_user"])')
HARBOR_PASS=$(python3 -c 'import json;print(json.load(open("/tmp/demo-kv.json"))["data"]["data"]["robot_secret"])')
rm -f /tmp/demo-kv.json
mkdir -p /tmp/demo-dockercfg
printf '{"auths":{"harbor.lab.local":{"auth":"%s"}}}' "$(printf '%s:%s' "$HARBOR_USER" "$HARBOR_PASS" | base64 | tr -d '\n')" > /tmp/demo-dockercfg/config.json
export DOCKER_CONFIG=/tmp/demo-dockercfg
"$CS" public-key --key hashivault://cosign > /tmp/demo-cosign.pub
if "$CS" verify --key hashivault://cosign --insecure-ignore-tlog "$IMAGE" >/dev/null 2>&1; then
  echo "PASS: image signature verified via Vault transit"
else
  echo "FAIL: signature verification failed"; exit 1
fi
for T in cyclonedx slsaprovenance1; do
  if "$CS" verify-attestation --key /tmp/demo-cosign.pub --insecure-ignore-tlog --type "$T" "$IMAGE" >/dev/null 2>&1; then
    echo "PASS: $T attestation verified"
  else
    echo "FAIL: $T attestation verification failed"; exit 1
  fi
done
echo "DEMO-VERIFY: ALL PASS"
