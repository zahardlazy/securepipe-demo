#!/usr/bin/env bash
# Acceptance test for the isolated SonarQube Community Build stack.
# Default: live health, TLS, project analysis, and Quality Gate checks.
# --restart: recreate only the SonarQube containers (no -v) and prove persistence.
# --lint-ci: validate the real GitLab CI configuration through GitLab's lint API.
# --all: run every check. No credential value is ever printed.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SONAR_DIR="$REPO/onprem/sonarqube"
CA="$HOME/lab-certs/lab-rootCA.pem"
SONAR_URL="https://sonarqube.lab.local"
PROJECT_KEY="securepipe-demo"
COMPOSE=(docker compose --project-directory "$SONAR_DIR" --env-file "$SONAR_DIR/.env" -f "$SONAR_DIR/compose.yaml")
CURL=(curl -sS --fail --cacert "$CA" --resolve sonarqube.lab.local:443:127.0.0.1)

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

wait_healthy() {
    local service state attempt
    for service in sonarqube-db sonarqube; do
        attempt=0
        while :; do
            state="$(docker inspect --format '{{.State.Health.Status}}' "$service" 2>/dev/null || echo missing)"
            [ "$state" = healthy ] && break
            attempt=$((attempt + 1))
            [ "$attempt" -lt 90 ] || fail "$service did not become healthy (state=$state)"
            sleep 2
        done
        pass "$service healthcheck is healthy"
    done
}

sonar_api() {
    local token="$1" path="$2" basic
    basic="$(printf '%s:' "$token" | base64 -w0)"
    "${CURL[@]}" --config <(printf 'header = "Authorization: Basic %s"\n' "$basic") "$SONAR_URL$path"
}

sonar_ncloc() {
    sonar_api "$1" "/api/measures/component?component=$PROJECT_KEY&metricKeys=ncloc" \
        | jq -er '.component.measures[] | select(.metric == "ncloc") | .value'
}

vault_sonar_token() {
    local root basic
    [ -r "$HOME/secrets/vault-root-token" ] || fail "Vault root token file is unavailable"
    root="$(<"$HOME/secrets/vault-root-token")"
    basic="$(printf 'X-Vault-Token: %s' "$root" | base64 -w0)"
    "${CURL[@]}" \
        --config <(printf 'header = "X-Vault-Token: %s"\n' "$root") \
        https://vault.lab.local/v1/kv/data/ci/sonarqube \
        | jq -er '.data.data.token | select(type == "string" and length > 0)'
}

check_core() {
    [ -f "$SONAR_DIR/compose.yaml" ] || fail "missing $SONAR_DIR/compose.yaml"
    [ -f "$SONAR_DIR/.env" ] || fail "missing $SONAR_DIR/.env"
    git -C "$REPO" check-ignore -q onprem/sonarqube/.env || fail "SonarQube .env is not gitignored"
    if git -C "$REPO" ls-files --error-unmatch onprem/sonarqube/.env >/dev/null 2>&1; then
        fail "SonarQube .env is tracked by git"
    fi
    "${COMPOSE[@]}" config --quiet
    wait_healthy

    # Compose pulls by digest, so the image has no local tag to inspect by name;
    # resolve it through the running container's image id instead.
    local image image_id digest
    image="$(docker inspect --format '{{.Config.Image}}' sonarqube)"
    image_id="$(docker inspect --format '{{.Image}}' sonarqube)"
    digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_id" | grep -F 'sha256:f95aaa9016dd4e92c7d70691167a6d96dbb5d8acffd61eba1cb4335d364a7840' || true)"
    [ -n "$digest" ] || fail "SonarQube is not running the pinned Community Build digest ($image)"
    pass "SonarQube image is pinned to $digest"

    image_id="$(docker inspect --format '{{.Image}}' sonarqube-db)"
    digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_id" | grep -F 'sha256:bb377b7239d2774ac8cc76f481596ce96c5a6b5e9d141f6d0a0ee371a6e7c0f2' || true)"
    [ -n "$digest" ] || fail "PostgreSQL is not running the pinned digest"
    pass "PostgreSQL image is pinned to $digest"

    docker inspect --format '{{json .NetworkSettings.Networks}}' sonarqube | jq -e 'has("lab")' >/dev/null \
        || fail "SonarQube is not on the lab network"
    docker inspect --format '{{json .HostConfig.PortBindings}}' sonarqube | jq -e '. == null or . == {}' >/dev/null \
        || fail "SonarQube publishes a host port instead of using edge TLS"
    pass "SonarQube is lab-network-only with no published host port"

    local health version token analyses measures gate ncloc analysis_key
    # /api/system/health needs admin since 26.10; /api/system/status is the
    # anonymous endpoint that reports the same readiness plus the version.
    health="$("${CURL[@]}" "$SONAR_URL/api/system/status")"
    printf '%s' "$health" | jq -e '.status == "UP"' >/dev/null || fail "SonarQube status is not UP"
    version="$(printf '%s' "$health" | jq -r '.version')"
    case "$version" in 26.10.*) ;; *) fail "unexpected SonarQube version: $version" ;; esac
    pass "edge TLS /api/system/status is UP (version $version)"

    token="$(vault_sonar_token)"
    # SonarQube 26.x renamed the measures parameter to "component" (/api/measures/component
    # rejects componentKey), and /api/projects/search needs project Browse rights that the
    # scanner token deliberately lacks. The measures response identifies the component, so
    # it proves existence without widening the CI credential.
    measures="$(sonar_api "$token" "/api/measures/component?component=$PROJECT_KEY&metricKeys=ncloc,alert_status")"
    printf '%s' "$measures" | jq -e --arg key "$PROJECT_KEY" '.component.key == $key' >/dev/null \
        || fail "SonarQube project $PROJECT_KEY is missing: $(printf '%s' "$measures" | jq -c '.errors // .')"
    ncloc="$(printf '%s' "$measures" | jq -r '.component.measures[] | select(.metric == "ncloc") | .value')"
    [[ "$ncloc" =~ ^[0-9]+$ ]] && [ "$ncloc" -gt 0 ] || fail "analysis contains no lines of code"
    pass "project $PROJECT_KEY is readable with the CI token ($ncloc lines of code)"

    analyses="$(sonar_api "$token" "/api/project_analyses/search?project=$PROJECT_KEY&ps=1")"
    printf '%s' "$analyses" | jq -e '.analyses | length > 0' >/dev/null \
        || fail "no completed SonarQube analysis exists"
    analysis_key="$(printf '%s' "$analyses" | jq -r '.analyses[0].key')"
    pass "completed analysis $analysis_key exists"

    gate="$(sonar_api "$token" "/api/qualitygates/project_status?projectKey=$PROJECT_KEY")"
    printf '%s' "$gate" | jq -e '.projectStatus.status == "OK"' >/dev/null \
        || fail "Quality Gate is not OK: $(printf '%s' "$gate" | jq -c '.projectStatus')"
    pass "SonarQube Quality Gate status is OK"
}

check_restart() {
    local token before after before_key before_ncloc after_ncloc
    token="$(vault_sonar_token)"
    before="$(sonar_api "$token" "/api/project_analyses/search?project=$PROJECT_KEY&ps=1")"
    before_key="$(printf '%s' "$before" | jq -r '.analyses[0].key')"
    before_ncloc="$(sonar_ncloc "$token")"

    echo "Recreating SonarQube containers without deleting volumes..."
    "${COMPOSE[@]}" down
    "${COMPOSE[@]}" up -d --wait
    wait_healthy

    after="$(sonar_api "$token" "/api/project_analyses/search?project=$PROJECT_KEY&ps=100")"
    printf '%s' "$after" | jq -e --arg key "$before_key" '.analyses[] | select(.key == $key)' >/dev/null \
        || fail "analysis $before_key was lost across restart"
    after_ncloc="$(sonar_ncloc "$token")"
    [ "$before_ncloc" = "$after_ncloc" ] || fail "line count changed across restart ($before_ncloc -> $after_ncloc)"
    pass "analysis $before_key and $after_ncloc lines of code persisted across container recreation"
}

check_ci_lint() {
    python3 - "$REPO" <<'PY'
import json
import os
from pathlib import Path
import ssl
import sys
import urllib.request

repo = Path(sys.argv[1])
pat_path = Path.home() / "secrets" / "gitlab-pat"
if not pat_path.is_file():
    raise SystemExit("FAIL: GitLab PAT file is unavailable")
pat = pat_path.read_text().strip()
content = (repo / "onprem" / "ci" / ".gitlab-ci.yml").read_text()
context = ssl.create_default_context(cafile=str(Path.home() / "lab-certs" / "lab-rootCA.pem"))
request = urllib.request.Request(
    "https://gitlab.lab.local/api/v4/projects/securepipe%2Fsecurepipe-demo/ci/lint",
    data=json.dumps({"content": content, "include_jobs": True}).encode(),
    headers={"PRIVATE-TOKEN": pat, "Content-Type": "application/json"},
)
with urllib.request.urlopen(request, context=context, timeout=30) as response:
    result = json.load(response)
if not result.get("valid"):
    raise SystemExit("FAIL: GitLab CI lint errors: " + json.dumps(result.get("errors", [])))
jobs = result.get("jobs") or []
sonar = next((job for job in jobs if job.get("name") == "sonarqube"), None)
if sonar is None:
    raise SystemExit("FAIL: linted pipeline has no sonarqube job")
print("PASS: GitLab CI lint is valid and includes the sonarqube job")
PY
}

mode="${1:---core}"
case "$mode" in
    --core) check_core ;;
    --restart) check_core; check_restart ;;
    --lint-ci) check_core; check_ci_lint ;;
    --all) check_core; check_restart; check_ci_lint ;;
    *) fail "usage: $0 [--core|--restart|--lint-ci|--all]" ;;
esac

echo "SONARQUBE-TEST-PASS ($mode)"
