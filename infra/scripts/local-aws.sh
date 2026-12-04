#!/usr/bin/env bash
# Isolated Moto Server + Terraform harness. It never calls a real AWS endpoint.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
LOCAL_DIR="$ROOT/.local"
TF_DATA_DIR="$ROOT/.terraform"
export TF_DATA_DIR

TERRAFORM_BIN=${TERRAFORM_BIN:-terraform}
EMULATOR_IMAGE=${EMULATOR_IMAGE:-motoserver/moto:5.1.17}
CONTAINER=${CONTAINER:-securepipe-aws-moto}
NETWORK=${NETWORK:-securepipe-aws-lab}
ENDPOINT=${ENDPOINT:-http://127.0.0.1:4566}
REGION=${REGION:-ap-southeast-1}
ACCOUNT=${ACCOUNT:-000000000000}
PREFIX=${PREFIX:-securepipe-lab}
ZERO_DIGEST=0000000000000000000000000000000000000000000000000000000000000000
IMAGE="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com/$PREFIX-demo@sha256:$ZERO_DIGEST"

STATE="$LOCAL_DIR/terraform.tfstate"
PLAN_FILE="$LOCAL_DIR/aws.tfplan"
PLAN_JSON="$LOCAL_DIR/plan.json"
OUTPUTS_JSON="$LOCAL_DIR/outputs.json"

TF_VARS=(
  -state="$STATE"
  -var="local_mode=true"
  -var="aws_account_id=$ACCOUNT"
  -var="aws_region=$REGION"
  -var="name_prefix=$PREFIX"
  -var="container_image=$IMAGE"
  -var="desired_count=1"
  -var="enable_alb=true"
  -var="alb_ingress_cidrs=[\"127.0.0.1/32\"]"
  -var="manage_github_oidc_provider=true"
  -var="github_oidc_thumbprint=6938fd4d98bab03faadb97b34396831e3780aea1"
  -var="github_repository=zahardlazy/securepipe-demo"
  -var="github_ref=refs/heads/main"
)

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

container_exists() {
  docker container inspect "$CONTAINER" >/dev/null 2>&1
}

network_exists() {
  docker network inspect "$NETWORK" >/dev/null 2>&1
}

require_tools() {
  command -v docker >/dev/null 2>&1 || fail 'docker is required in WSL.'
  command -v curl >/dev/null 2>&1 || fail 'curl is required in WSL.'
  command -v python3 >/dev/null 2>&1 || fail 'python3 is required in WSL.'
  docker info >/dev/null 2>&1 || fail 'Docker daemon is unavailable; no sudo will be attempted.'
  if [[ "${1:-}" != "doctor" ]]; then
    command -v "$TERRAFORM_BIN" >/dev/null 2>&1 || fail "terraform not found: $TERRAFORM_BIN"
  fi
}

assert_container_ownership() {
  local scope image
  scope=$(docker inspect --format '{{ index .Config.Labels "securepipe.scope" }}' "$CONTAINER")
  image=$(docker inspect --format '{{ .Config.Image }}' "$CONTAINER")
  [[ "$scope" == "aws-lab" ]] || fail "Container name $CONTAINER exists but is not labeled securepipe.scope=aws-lab."
  [[ "$image" == "$EMULATOR_IMAGE" ]] || fail "Container $CONTAINER uses an unexpected image; refusing to modify it."
}

assert_network_ownership() {
  local scope
  scope=$(docker network inspect --format '{{ index .Labels "securepipe.scope" }}' "$NETWORK")
  [[ "$scope" == "aws-lab" ]] || fail "Network name $NETWORK exists but is not labeled securepipe.scope=aws-lab."
}

start_moto() {
  require_tools start

  if network_exists; then
    assert_network_ownership
  else
    docker network create \
      --label securepipe.scope=aws-lab \
      --label securepipe.project=securepipe-demo \
      "$NETWORK" >/dev/null
  fi

  if container_exists; then
    assert_container_ownership
    if [[ "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")" != "true" ]]; then
      docker start "$CONTAINER" >/dev/null
    fi
  else
    if ! docker image inspect "$EMULATOR_IMAGE" >/dev/null 2>&1; then
      docker pull "$EMULATOR_IMAGE" >/dev/null
    fi
    docker run -d \
      --name "$CONTAINER" \
      --network "$NETWORK" \
      --publish 127.0.0.1:4566:5000 \
      --label securepipe.scope=aws-lab \
      --label securepipe.project=securepipe-demo \
      --env MOTO_HOST=0.0.0.0 \
      --env MOTO_PORT=5000 \
      --env AWS_DEFAULT_REGION="$REGION" \
      "$EMULATOR_IMAGE" >/dev/null
  fi

  local attempt health
  for attempt in $(seq 1 60); do
    if health=$(curl --noproxy '*' -fsS "$ENDPOINT/moto-api/data.json" 2>/dev/null); then
      if printf '%s' "$health" | python3 -c '
import json, sys
payload = json.load(sys.stdin)
sys.exit(0 if isinstance(payload, dict) else 1)
'; then
        printf 'Moto Server READY at %s (account %s, image %s).\n' "$ENDPOINT" "$ACCOUNT" "$EMULATOR_IMAGE"
        return 0
      fi
    fi
    sleep 2
  done

  docker logs --tail 80 "$CONTAINER" >&2 || true
  fail 'Moto Server did not become healthy within 120 seconds.'
}

terraform_init() {
  mkdir -p "$LOCAL_DIR"
  "$TERRAFORM_BIN" -chdir="$ROOT" init -input=false -no-color
  "$TERRAFORM_BIN" -chdir="$ROOT" validate -no-color
}

plan() {
  start_moto
  terraform_init
  "$TERRAFORM_BIN" -chdir="$ROOT" plan -input=false -no-color \
    "${TF_VARS[@]}" -out="$PLAN_FILE"
  "$TERRAFORM_BIN" -chdir="$ROOT" show -json "$PLAN_FILE" > "$PLAN_JSON"
  python3 "$ROOT/tests/verify_plan.py" "$PLAN_JSON" \
    --account "$ACCOUNT" \
    --image "$IMAGE" \
    --repository "$PREFIX-demo" \
    --secret-name "$PREFIX/runtime/demo-token"
}

apply() {
  plan
  "$TERRAFORM_BIN" -chdir="$ROOT" apply -input=false -auto-approve -no-color "$PLAN_FILE"
  "$TERRAFORM_BIN" -chdir="$ROOT" output -state="$STATE" -json > "$OUTPUTS_JSON"
  verify
}

out() {
  "$TERRAFORM_BIN" -chdir="$ROOT" output -state="$STATE" -raw "$1"
}

verify() {
  container_exists || fail 'Moto Server container is not present; run start first.'
  assert_container_ownership
  [[ -f "$PLAN_JSON" ]] || fail 'Terraform plan JSON is missing; run plan or apply first.'
  [[ -f "$OUTPUTS_JSON" ]] || fail 'Terraform outputs are missing; run apply first.'

  python3 "$ROOT/tests/test_workflows.py" -v
  python3 "$ROOT/tests/verify_plan.py" "$PLAN_JSON" \
    --account "$ACCOUNT" \
    --image "$IMAGE" \
    --repository "$PREFIX-demo" \
    --secret-name "$PREFIX/runtime/demo-token"

  local python_bin=python3
  if ! docker exec "$CONTAINER" sh -c 'command -v python3 >/dev/null 2>&1'; then
    python_bin=python
  fi

  docker exec -i "$CONTAINER" "$python_bin" - \
    --account "$ACCOUNT" \
    --region "$REGION" \
    --image "$IMAGE" \
    --repository "$(out ecr_repository_name)" \
    --secret-arn "$(out runtime_secret_arn)" \
    --kms-key-arn "$(out kms_key_arn)" \
    --task-family "$(out task_family)" \
    --cluster "$(out cluster_name)" \
    --service "$(out service_name)" \
    --alb-name "$(out alb_name)" \
    --oidc-provider-arn "$(out github_oidc_provider_arn)" \
    --deploy-role "$(out github_deploy_role_name)" \
    --repository-owner zahardlazy \
    --repository-name securepipe-demo \
    --log-group "$(out log_group_name)" \
    --vpc-id "$(out vpc_id)" \
    < "$ROOT/tests/verify_moto.py"

  summary
}

summary() {
  [[ -f "$PLAN_JSON" ]] || fail 'Terraform plan JSON is missing.'
  python3 - "$PLAN_JSON" "$OUTPUTS_JSON" <<'PY'
import collections
import json
import pathlib
import sys

plan = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
outputs = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
changes = [r for r in plan.get("resource_changes", []) if r.get("mode") == "managed"]
counts = collections.Counter(change["type"] for change in changes)
actions = collections.Counter(
    action for change in changes for action in change["change"]["actions"]
)
print(f"terraform_managed_resources={len(changes)}")
print("terraform_actions=" + json.dumps(dict(sorted(actions.items())), sort_keys=True))
for resource_type, count in sorted(counts.items()):
    print(f"{resource_type}={count}")
for name in (
    "local_mode", "aws_account_id", "aws_region", "ecr_repository_url",
    "cluster_name", "service_name", "runtime_secret_arn",
    "github_deploy_role_arn", "alb_dns_name",
):
    print(f"{name}={outputs.get(name, {}).get('value', '')}")
PY
}

status() {
  require_tools doctor
  if container_exists; then
    assert_container_ownership
    printf 'container=%s running=%s\n' "$CONTAINER" "$(docker inspect --format '{{.State.Running}}' "$CONTAINER")"
    curl --noproxy '*' -fsS "$ENDPOINT/moto-api/data.json" | python3 -m json.tool
  else
    printf 'container=%s absent\n' "$CONTAINER"
  fi
}

stop() {
  require_tools doctor
  if container_exists; then
    assert_container_ownership
    docker rm --force "$CONTAINER" >/dev/null
    printf 'Removed lab-owned Moto Server container %s; Terraform evidence in %s was kept.\n' "$CONTAINER" "$LOCAL_DIR"
  fi
  if network_exists; then
    assert_network_ownership
    docker network rm "$NETWORK" >/dev/null
    printf 'Removed lab-owned Docker network %s.\n' "$NETWORK"
  fi
}

case "${1:-help}" in
  start) start_moto ;;
  plan) plan ;;
  apply) apply ;;
  verify) verify ;;
  test) verify ;;
  summary) summary ;;
  status) status ;;
  stop) stop ;;
  doctor) require_tools doctor; printf '%s\n' 'Local AWS harness prerequisites are present.' ;;
  help|*)
    printf '%s\n' 'Usage: infra/scripts/local-aws.sh {start|plan|apply|verify|test|summary|status|stop|doctor}'
    ;;
esac
