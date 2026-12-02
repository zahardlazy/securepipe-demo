#!/usr/bin/env bash
# Idempotent SonarQube Community Build bootstrap for the SecurePipe WSL lab.
# Creates local-only secrets, starts the isolated stack, creates a least-privilege
# scanner user/token, stores the token in Vault, and configures the Quality Gate.
# Pass --analyze to run one real project analysis after bootstrap.
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SONAR_DIR="$REPO/onprem/sonarqube"
ENV_FILE="$SONAR_DIR/.env"
CA="$HOME/lab-certs/lab-rootCA.pem"
SONAR_URL="https://sonarqube.lab.local"
VAULT_URL="https://vault.lab.local"
PROJECT_KEY="securepipe-demo"
SCANNER_IMAGE="sonarsource/sonar-scanner-cli:12.4.0.4321_8.4.0@sha256:6e6eca4d552695a98fb7dab84f0c1bd0885ebbfe272654d1552e24bd7f452d51"
COMPOSE=(docker compose --project-directory "$SONAR_DIR" --env-file "$ENV_FILE" -f "$SONAR_DIR/compose.yaml")

[ -r "$CA" ] || { echo "ERROR: lab CA not found at $CA; run onprem/certs/make-certs.sh first" >&2; exit 1; }

if [ ! -f "$ENV_FILE" ]; then
    python3 - "$ENV_FILE" <<'PY'
import base64
import os
from pathlib import Path
import secrets
import sys

path = Path(sys.argv[1])
values = {
    "SONAR_DB_PASSWORD": secrets.token_urlsafe(36),
    "SONAR_JWT_SECRET": base64.b64encode(secrets.token_bytes(32)).decode(),
    "SONAR_ADMIN_PASSWORD": secrets.token_urlsafe(36),
    "SONAR_CI_PASSWORD": secrets.token_urlsafe(36),
}
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, "w") as handle:
    for key, value in values.items():
        handle.write(f"{key}={value}\n")
PY
    echo "Created $ENV_FILE (mode 600, values not printed)"
else
    echo "Using existing $ENV_FILE (values not printed)"
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a
for name in SONAR_DB_PASSWORD SONAR_JWT_SECRET SONAR_ADMIN_PASSWORD SONAR_CI_PASSWORD; do
    [ -n "${!name:-}" ] || { echo "ERROR: $name is missing from $ENV_FILE" >&2; exit 1; }
done

docker network inspect lab >/dev/null 2>&1 || docker network create lab
"${COMPOSE[@]}" up -d --wait

attempt=0
until curl -fsS --cacert "$CA" --resolve sonarqube.lab.local:443:127.0.0.1 \
    "$SONAR_URL/api/system/status" | jq -e '.status == "UP"' >/dev/null 2>&1; do
    attempt=$((attempt + 1))
    [ "$attempt" -lt 90 ] || { echo "ERROR: SonarQube did not become healthy through edge TLS" >&2; exit 1; }
    sleep 2
done

sonar_api() {
    local login="$1" password="$2" method="$3" path="$4"
    shift 4
    curl -sS --fail-with-body --cacert "$CA" \
        --resolve sonarqube.lab.local:443:127.0.0.1 \
        --user "$login:$password" -X "$method" "$@" "$SONAR_URL$path"
}

# Replace the default admin/admin credential on first boot. On later runs the
# configured password is already active and this step is a no-op.
if ! sonar_api admin "$SONAR_ADMIN_PASSWORD" GET /api/users/current >/dev/null 2>&1; then
    sonar_api admin admin POST /api/users/change_password \
        --data-urlencode "login=admin" \
        --data-urlencode "password=$SONAR_ADMIN_PASSWORD" \
        --data-urlencode "previousPassword=admin" >/dev/null
    echo "Changed the default SonarQube administrator password"
fi
sonar_api admin "$SONAR_ADMIN_PASSWORD" GET /api/users/current >/dev/null

# Dedicated scanner account; the CI token is not an administrator token.
if ! sonar_api admin "$SONAR_ADMIN_PASSWORD" GET '/api/users/search?q=securepipe-ci&ps=100' \
    | jq -e '.users[] | select(.login == "securepipe-ci")' >/dev/null 2>&1; then
    sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/users/create \
        --data-urlencode "login=securepipe-ci" \
        --data-urlencode "name=SecurePipe CI" \
        --data-urlencode "email=ci@lab.local" \
        --data-urlencode "password=$SONAR_CI_PASSWORD" \
        --data-urlencode "local=true" >/dev/null
fi
# /api/users/update_password was removed in SonarQube 26.x, so a scanner account
# whose password no longer matches .env is recreated instead of reset.
if ! sonar_api securepipe-ci "$SONAR_CI_PASSWORD" GET /api/users/current >/dev/null 2>&1; then
    sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/users/delete \
        --data-urlencode "login=securepipe-ci" >/dev/null 2>&1 || true
    sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/users/create \
        --data-urlencode "login=securepipe-ci" \
        --data-urlencode "name=SecurePipe CI" \
        --data-urlencode "email=ci@lab.local" \
        --data-urlencode "password=$SONAR_CI_PASSWORD" \
        --data-urlencode "local=true" >/dev/null
fi
sonar_api securepipe-ci "$SONAR_CI_PASSWORD" GET /api/users/current >/dev/null

# SonarQube 26.x: add_user rejects the default group, and the gate endpoints take
# gateName (the numeric gateId form was removed).
sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/user_groups/add_user \
    --data-urlencode "name=sonar-users" \
    --data-urlencode "login=securepipe-ci" >/dev/null 2>&1 || true

sonar_api admin "$SONAR_ADMIN_PASSWORD" GET "/api/projects/search?projects=$PROJECT_KEY" \
    | jq -e '.components[] | select(.key == "securepipe-demo")' >/dev/null 2>&1 \
    || sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/projects/create \
        --data-urlencode "name=SecurePipe Demo" \
        --data-urlencode "project=$PROJECT_KEY" \
        --data-urlencode "visibility=private" >/dev/null

# SonarQube 26.x: the scanner account can push an analysis with "scan" alone, but reading
# back measures/quality-gate data needs the project-level User and CodeViewer permissions.
for permission in user codeviewer; do
    sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/permissions/add_user \
        --data-urlencode "login=securepipe-ci" \
        --data-urlencode "projectKey=$PROJECT_KEY" \
        --data-urlencode "permission=$permission" >/dev/null
done

# Lab gate: block a new-code security rating worse than C. Critical dependency
# CVEs remain enforced by the existing Trivy quality-gate job.
sonar_api admin "$SONAR_ADMIN_PASSWORD" GET /api/qualitygates/list \
    | jq -e '.qualitygates[] | select(.name == "securepipe-gate")' >/dev/null 2>&1 \
    || sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/qualitygates/create \
        --data-urlencode "name=securepipe-gate" >/dev/null
sonar_api admin "$SONAR_ADMIN_PASSWORD" GET '/api/qualitygates/show?name=securepipe-gate' \
    | jq -e '.conditions[] | select(.metric == "new_security_rating")' >/dev/null 2>&1 \
    || sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/qualitygates/create_condition \
        --data-urlencode "gateName=securepipe-gate" \
        --data-urlencode "metric=new_security_rating" \
        --data-urlencode "op=GT" \
        --data-urlencode "error=3" >/dev/null
sonar_api admin "$SONAR_ADMIN_PASSWORD" POST /api/qualitygates/select \
    --data-urlencode "gateName=securepipe-gate" \
    --data-urlencode "projectKey=$PROJECT_KEY" >/dev/null

# Rotate only this scanner token. Values are never echoed or written to the repo.
sonar_api securepipe-ci "$SONAR_CI_PASSWORD" POST /api/user_tokens/revoke \
    --data-urlencode "name=gitlab-ci" >/dev/null 2>&1 || true
SONAR_TOKEN="$(sonar_api securepipe-ci "$SONAR_CI_PASSWORD" POST /api/user_tokens/generate \
    --data-urlencode "name=gitlab-ci" \
    --data-urlencode "type=USER_TOKEN" \
    --data-urlencode "login=securepipe-ci" | jq -er '.token')"
[ -n "$SONAR_TOKEN" ] || { echo "ERROR: SonarQube returned an empty scanner token" >&2; exit 1; }

# Vault must be unsealed before the CI role/policy and token are written.
if ! curl -fsS --cacert "$CA" "$VAULT_URL/v1/sys/health" | jq -e '.sealed == false' >/dev/null 2>&1; then
    bash "$REPO/onprem/vault-unseal.sh" >/dev/null
fi
VAULT_ROOT_TOKEN="$(<"$HOME/secrets/vault-root-token")"
vault_write() {
    local path="$1"
    curl -fsS --cacert "$CA" \
        --config <(printf 'header = "X-Vault-Token: %s"\n' "$VAULT_ROOT_TOKEN") \
        -H 'Content-Type: application/json' -X PUT --data-binary @- "$VAULT_URL$path" >/dev/null
}

jq -n --rawfile policy "$REPO/onprem/vault/policy/sonarqube-ci.hcl" '{policy: $policy}' \
    | vault_write /v1/sys/policies/acl/sonarqube-ci
cat <<'JSON' | vault_write /v1/auth/jwt/role/gitlab-ci-sonarqube
{
  "role_type": "jwt",
  "user_claim": "sub",
  "bound_audiences": ["https://vault.lab.local"],
  "token_policies": ["sonarqube-ci"],
  "token_ttl": "15m",
  "token_max_ttl": "15m",
  "bound_claims_type": "string",
  "bound_claims": {
    "project_path": ["securepipe/securepipe-demo"]
  }
}
JSON
# kv-v2 rejects an unwrapped payload with "no data provided", so the secret goes
# in under the required "data" key.
SONAR_TOKEN="$SONAR_TOKEN" jq -n \
    '{data: {token: env.SONAR_TOKEN, host_url: "https://sonarqube.lab.local", project_key: "securepipe-demo"}}' \
    | vault_write /v1/kv/data/ci/sonarqube

echo "SonarQube scanner token stored in Vault at kv/ci/sonarqube (value not printed)"
echo "Quality Gate securepipe-gate selected for $PROJECT_KEY"

if [ "${1:-}" = "--analyze" ]; then
    analysis_dir="$(mktemp -d "$REPO/onprem/tmp/sonarqube-analysis.XXXXXX")"
    scanner_home="$REPO/onprem/tmp/sonarqube-scanner-home"
    trap 'rm -rf "$analysis_dir"' EXIT
    mkdir -p "$analysis_dir/onprem/sonarqube" "$analysis_dir/onprem/ci/scripts" "$scanner_home"
    cp -a "$REPO/app" "$analysis_dir/app"
    cp "$SONAR_DIR/sonar-project.properties" "$analysis_dir/onprem/sonarqube/sonar-project.properties"
    cp "$REPO/onprem/ci/scripts/run_sonarqube.sh" "$analysis_dir/onprem/ci/scripts/run_sonarqube.sh"
    export SONAR_TOKEN
    docker run --rm --network lab --user "$(id -u):$(id -g)" \
        -e SONAR_TOKEN -e SONAR_HOST_URL="$SONAR_URL" \
        -e SONAR_USER_HOME=/opt/sonar-scanner/.sonar \
        -e SONAR_CA_CERT=/usr/local/share/ca-certificates/lab-rootCA.crt \
        -v "$analysis_dir:/usr/src" \
        -v "$scanner_home:/opt/sonar-scanner/.sonar" \
        -v "$CA:/usr/local/share/ca-certificates/lab-rootCA.crt:ro" \
        --entrypoint bash "$SCANNER_IMAGE" onprem/ci/scripts/run_sonarqube.sh
    echo "SonarQube project analysis completed (scanner token not printed)"
fi

echo "SONARQUBE-BOOTSTRAP-DONE"
