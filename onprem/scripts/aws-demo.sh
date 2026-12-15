#!/usr/bin/env bash
# onprem/scripts/aws-demo.sh - the AWS fallback in one command.
#
#   up       build or wake the lab, copy the image the on-prem cluster runs (with
#            signature and attestations) to ECR, deploy through GitHub Actions
#   deploy   send the image the on-prem cluster runs now to the AWS service
#   copy     only copy that image to ECR with its proofs and verify them there (no deployment)
#   hook     install or update the admission hook on the running service
#   wake     service and load balancer back without a GitHub run (after the first up)
#   fake     try to deploy an unsigned image; the admission hook must refuse it
#   sleep    stop what costs by the hour (Fargate task, load balancer); keep the
#            image, IAM, OIDC trust and network for the next "up"
#   destroy  remove everything
#   status   what is running
#   env      the names a shell needs (profile, region, ECR repository, load balancer)
#   logs     what the admission hook decided and how each ECS deployment ended
#            (default: last 48 hours; logs 2026-12-12 for one UTC day). Read only.
#
# Needs: gh auth login, and AWS rights: the operator key (profile securepipe-key, made once by
# onprem/aws/operator/make-key.sh, no sign-in after that) or else aws login --profile securepipe.
set -euo pipefail
REPO_DIR=$(cd "$(dirname "$0")/../.." && pwd)
cd "$REPO_DIR"
export PATH="$HOME/.local/bin:$PATH"
PROFILE=${SP_AWS_PROFILE:-$(aws configure list-profiles 2>/dev/null | grep -qx securepipe-key && echo securepipe-key || echo securepipe)}
REGION=ap-southeast-2 PREFIX=securepipe-lab GH_REPO=zahardlazy/securepipe-demo
# state and variables are untracked; they stay in the main checkout
AWS_DIR=${SP_AWS_DIR:-$HOME/securepipe-demo/infra/.local}
TFVARS=$AWS_DIR/aws.tfvars STATE=$AWS_DIR/aws.tfstate
SECRET=$PREFIX/runtime/demo-token
HOOK_DIR=$REPO_DIR/onprem/aws/admission

die() { printf '[aws] ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '[aws] %s\n' "$*"; }
creds() { # session credentials are short-lived: refresh before each long step
    local env
    env=$(aws configure export-credentials --profile "$PROFILE" --format env 2>/dev/null) ||
        die "no AWS rights for profile $PROFILE: run onprem/aws/operator/make-key.sh (or aws login --profile $PROFILE)"
    eval "$env"
}
tf() { terraform -chdir="$REPO_DIR/infra" "$@"; }
out() { tf output -state="$STATE" -raw "$1"; }

live_digest() { # SP_DIGEST overrides it, for example to start from an older release
    local image
    if [ -n "${SP_DIGEST:-}" ]; then echo "$SP_DIGEST"; return; fi
    image=$(kubectl -n securepipe-app get deploy securepipe-app \
        -o jsonpath='{.spec.template.spec.containers[0].image}')
    [[ $image == *@sha256:* ]] || die "the on-prem app is not pinned by digest"
    echo "${image#*@}"
}

apply() { # <desired_count> <enable_alb> <digest>
    local account cidrs='[]' image
    creds
    account=$(aws sts get-caller-identity --query Account --output text)
    image="$account.dkr.ecr.$REGION.amazonaws.com/$PREFIX-demo@$3"
    if [ "$2" = true ]; then
        cidrs="[\"$(curl -fsS -m 10 https://checkip.amazonaws.com)/32\"]"
    fi
    tf init -input=false >/dev/null
    tf apply -input=false -auto-approve -no-color -state="$STATE" -var-file="$TFVARS" \
        -var "desired_count=$1" -var "enable_alb=$2" -var "alb_ingress_cidrs=$cidrs" \
        -var "container_image=$image" >"$AWS_DIR/apply.txt" 2>&1 ||
        { grep -A4 '^Error' "$AWS_DIR/apply.txt" >&2; die "terraform apply failed"; }
    grep '^Apply complete' "$AWS_DIR/apply.txt"
}

secret_value() { # the task cannot start without a value; Terraform stores none
    creds
    if aws secretsmanager get-secret-value --region "$REGION" --secret-id "$SECRET" \
        --query VersionId --output text >/dev/null 2>&1; then return; fi
    local f
    f=$(mktemp)
    python3 -c 'import secrets; print(secrets.token_urlsafe(24), end="")' >"$f"
    aws secretsmanager put-secret-value --region "$REGION" --secret-id "$SECRET" \
        --secret-string "file://$f" --query Name --output text >/dev/null
    rm -f "$f"
    log "runtime secret filled with a fresh random token"
}

push_image() { # <digest>
    local digest=$1 registry repo work copied
    creds
    repo=$(out ecr_repository_url)
    registry=${repo%%/*}
    if aws ecr describe-images --region "$REGION" --repository-name "${repo#*/}" \
        --image-ids "imageDigest=$digest" >/dev/null 2>&1; then
        log "AWS already holds ${digest:0:19}..."
    else
        work=$(mktemp -d)
        cat /etc/ssl/certs/ca-certificates.crt "$HOME/lab-certs/lab-rootCA.pem" >"$work/ca.pem"
        (
            export DOCKER_CONFIG=$work SSL_CERT_FILE=$work/ca.pem
            cosign login harbor.lab.local -u 'robot$securepipe+ci' --password-stdin \
                <"$HOME/secrets/harbor-robot-securepipe-ci.secret" >/dev/null 2>&1
            aws ecr get-login-password --region "$REGION" |
                cosign login "$registry" -u AWS --password-stdin >/dev/null 2>&1
            timeout 300 cosign copy "harbor.lab.local/securepipe/app@$digest" \
                "$repo:onprem-${digest:7:12}" >"$AWS_DIR/copy.txt" 2>&1
        ) || { rm -rf "$work"; die "image copy failed, see $AWS_DIR/copy.txt"; }
        rm -rf "$work"
        copied=$(aws ecr get-login-password --region "$REGION" |
            python3 onprem/scripts/copy-referrers.py "$digest" "$registry" "${repo#*/}" | tail -1)
        log "image copied to AWS unchanged: ${digest:0:19}... (${copied/referrers copied/proofs with it})"
    fi
    verify_image "$repo@$digest"
}

verify_image() { # <repo@digest>
    local work type
    creds
    work=$(mktemp -d)
    aws ecr get-login-password --region "$REGION" |
        DOCKER_CONFIG=$work cosign login "${1%%/*}" -u AWS --password-stdin >/dev/null 2>&1
    DOCKER_CONFIG=$work cosign verify --key onprem/k8s/cosign.pub --insecure-ignore-tlog=true "$1" \
        >/dev/null 2>&1 || { rm -rf "$work"; die "signature does not verify on ECR"; }
    for type in cyclonedx slsaprovenance1; do
        DOCKER_CONFIG=$work cosign verify-attestation --key onprem/k8s/cosign.pub \
            --insecure-ignore-tlog=true --type "$type" "$1" >/dev/null 2>&1 ||
            { rm -rf "$work"; die "$type attestation does not verify on ECR"; }
    done
    rm -rf "$work"
    log "signature, SBOM and provenance verified on ECR"
}

hook_tf() { # <apply|destroy>: the admission hook, with its own state
    local package=$AWS_DIR/admission.zip
    python3 - "$HOOK_DIR" "$REPO_DIR/onprem/k8s/cosign.pub" "$package" <<'PY'
import sys, zipfile
from pathlib import Path
src, key, package = map(Path, sys.argv[1:])
with zipfile.ZipFile(package, "w") as z:
    for path in (src / "index.mjs", src / "verify.mjs", key):
        info = zipfile.ZipInfo(path.name)  # fixed date: same content, same package
        info.external_attr = 0o644 << 16
        z.writestr(info, path.read_bytes())
PY
    creds
    terraform -chdir="$HOOK_DIR" init -input=false >/dev/null
    terraform -chdir="$HOOK_DIR" "$1" -input=false -auto-approve -no-color -state="$AWS_DIR/admission.tfstate" \
        -var "region=$REGION" -var "prefix=$PREFIX" -var "package=$package" >"$AWS_DIR/admission.txt" 2>&1 ||
        { grep -A4 '^Error' "$AWS_DIR/admission.txt" >&2; die "admission hook: terraform $1 failed"; }
}
hook_out() { terraform -chdir="$HOOK_DIR" output -state="$AWS_DIR/admission.tfstate" -raw "$1"; }

attach_hook() { # ECS calls the function before it starts any task of a new revision
    creds
    local config
    config=$(python3 -c 'import json, sys
print(json.dumps({"deploymentCircuitBreaker": {"enable": True, "rollback": True}, "maximumPercent": 200, "minimumHealthyPercent": 0,
    "lifecycleHooks": [{"hookTargetArn": sys.argv[1], "roleArn": sys.argv[2], "lifecycleStages": ["PRE_SCALE_UP"]}]}))' \
        "$(hook_out function_arn)" "$(hook_out invoke_role_arn)")
    aws ecs update-service --region "$REGION" --cluster "$PREFIX-cluster" --service "$PREFIX-service" \
        --deployment-configuration "$config" >/dev/null
    hooked || die "the admission hook is not attached to the service"
    log "admission hook attached: ECS checks the signature before it starts anything"
}
hooked() {
    [ "$(aws ecs describe-services --region "$REGION" --cluster "$PREFIX-cluster" --services "$PREFIX-service" \
        --query 'length(services[0].deploymentConfiguration.lifecycleHooks || `[]`)' --output text)" = 1 ]
}

hook_verdict() { # <epoch milliseconds> <digest>: what the hook wrote about this image
    local line=""
    for _ in $(seq 1 60); do
        line=$(aws logs filter-log-events --region "$REGION" --log-group-name "/aws/lambda/$PREFIX-admission" \
            --start-time "$1" --filter-pattern "\"$2\"" --query 'events[].message' --output text | grep -oE '(ALLOW|DENY) .*' | head -1)
        [ -n "$line" ] && break
        sleep 3
    done
    [ -n "$line" ] || die "the admission hook wrote no decision"
    echo "${line%% *}: ${line##*[0-9a-f]: }"
}

start_revision() { # <image>: register the same task with another image and deploy it; prints the deployment
    local task
    task=$(aws ecs describe-task-definition --region "$REGION" --task-definition "$PREFIX-demo" --query taskDefinition --output json |
        python3 -c 'import json, sys
t = json.load(sys.stdin)
keep = ("family", "taskRoleArn", "executionRoleArn", "networkMode", "containerDefinitions", "requiresCompatibilities", "cpu", "memory", "runtimePlatform", "ephemeralStorage")
t = {k: t[k] for k in keep if k in t}
t["containerDefinitions"][0]["image"] = sys.argv[1]
print(json.dumps(t))' "$1")
    task=$(aws ecs register-task-definition --region "$REGION" --cli-input-json "$task" --query taskDefinition.taskDefinitionArn --output text)
    aws ecs update-service --region "$REGION" --cluster "$PREFIX-cluster" --service "$PREFIX-service" --task-definition "$task" >/dev/null
    echo "$task"
}

wait_deployment() { # prints the final state of the newest deployment
    local arn state=""
    for _ in $(seq 1 100); do
        arn=$(aws ecs list-service-deployments --region "$REGION" --cluster "$PREFIX-cluster" --service "$PREFIX-service" \
            --query 'serviceDeployments[0].serviceDeploymentArn' --output text)
        state=$(aws ecs describe-service-deployments --region "$REGION" --service-deployment-arns "$arn" \
            --query 'serviceDeployments[0].status' --output text)
        case $state in SUCCESSFUL | STOPPED | ROLLBACK_SUCCESSFUL | ROLLBACK_FAILED) break ;; esac
        sleep 6
    done
    echo "$state"
}

deploy() { # the image that runs on-prem now, with its proofs
    local digest since repo verdict
    digest=$(live_digest)
    push_image "$digest"
    repo=$(out ecr_repository_url)
    since=$(date +%s%3N)
    start_revision "$repo@$digest" >/dev/null
    verdict=$(hook_verdict "$since" "$digest") || true
    log "admission check in AWS -> ${verdict:-no decision}"
    [ "$(wait_deployment)" = SUCCESSFUL ] && [[ $verdict == ALLOW* ]] || die "the deployment did not succeed"
    log "deployed ${digest:0:19}... to AWS"
}

fake() { # somebody with AWS rights deploys an image that the pipeline never signed
    creds
    local repo digest since task state work tag verdict
    repo=$(out ecr_repository_url)
    hooked || die "no admission hook on the service: run up first"
    work=$(mktemp -d)
    tag=fake-$(date +%H%M%S)
    docker rmi "$repo:$tag" >/dev/null 2>&1 || true
    task=$(docker create alpine:3.20)
    docker export "$task" | docker import - "$repo:$tag" >/dev/null
    docker rm "$task" >/dev/null
    aws ecr get-login-password --region "$REGION" | docker --config "$work" login -u AWS --password-stdin "${repo%%/*}" >/dev/null 2>&1
    docker --config "$work" push -q "$repo:$tag" >/dev/null
    rm -rf "$work"
    docker rmi "$repo:$tag" >/dev/null 2>&1 || true
    digest=$(aws ecr describe-images --region "$REGION" --repository-name "${repo#*/}" --image-ids "imageTag=$tag" --query 'imageDetails[0].imageDigest' --output text)
    log "unsigned image pushed to AWS: ${digest:0:19}..."
    since=$(date +%s%3N)
    task=$(start_revision "$repo@$digest")
    log "deployment requested"
    verdict=$(hook_verdict "$since" "$digest") || true
    log "admission check in AWS -> ${verdict:-no decision}"
    state=$(wait_deployment)
    log "deployment -> $state"
    aws ecs deregister-task-definition --region "$REGION" --task-definition "$task" >/dev/null
    aws ecr batch-delete-image --region "$REGION" --repository-name "${repo#*/}" --image-ids "imageDigest=$digest" >/dev/null
    [ "$state" = ROLLBACK_SUCCESSFUL ] && [[ $verdict == DENY* ]] || die "expected a refusal by the admission hook and a rollback"
    log "the unsigned image never started"
}

latest_run() { gh run list -R "$GH_REPO" -w deploy.yml -L 1 --json databaseId -q '.[0].databaseId'; }

github_deploy() {
    creds
    gh variable set AWS_REGION -R "$GH_REPO" -b "$REGION"
    gh variable set AWS_LAB_ACCOUNT_ID -R "$GH_REPO" -b "$(out aws_account_id)"
    gh variable set AWS_DEPLOY_ROLE_ARN -R "$GH_REPO" -b "$(out github_deploy_role_arn)"
    gh variable set ECS_CLUSTER_NAME -R "$GH_REPO" -b "$(out cluster_name)"
    gh variable set ECS_SERVICE_NAME -R "$GH_REPO" -b "$(out service_name)"
    local before id=""
    before=$(latest_run)
    gh workflow run deploy.yml -R "$GH_REPO" --ref main
    for _ in $(seq 1 30); do
        id=$(latest_run)
        [ "$id" != "$before" ] && break
        sleep 3
    done
    [ "$id" != "$before" ] || die "GitHub did not start the deploy run"
    log "GitHub Actions run $id"
    gh run watch "$id" -R "$GH_REPO" --interval 15 --exit-status >/dev/null ||
        die "deploy run failed: gh run view $id -R $GH_REPO --log-failed"
    # the workflow also ends green when ECS refused the image and went back to the old one
    [ "$(wait_deployment)" = SUCCESSFUL ] || die "ECS rolled the deployment back: see the log group /aws/lambda/$PREFIX-admission"
    log "GitHub Actions deploy succeeded (OIDC)"
}

check_alb() {
    creds
    local url body=""
    url="http://$(out alb_dns_name)"
    for _ in $(seq 1 40); do
        body=$(curl -fsS -m 5 "$url/health" 2>/dev/null) && break
        sleep 6
    done
    [ -n "$body" ] || die "$url/health does not answer"
    log "$url/health -> $body"
    log "$url/ -> $(curl -fsS -m 5 "$url/")"
}

stop_tasks() { # removing the load balancer can leave the old deployment's task running
    local task
    creds
    for task in $(aws ecs list-tasks --region "$REGION" --cluster "$PREFIX-cluster" --query 'taskArns' --output text); do
        aws ecs stop-task --region "$REGION" --cluster "$PREFIX-cluster" --task "$task" \
            --reason "aws-demo sleep" >/dev/null
        aws ecs wait tasks-stopped --region "$REGION" --cluster "$PREFIX-cluster" --tasks "$task"
    done
    [ -z "$(aws ecs list-tasks --region "$REGION" --cluster "$PREFIX-cluster" --query 'taskArns' --output text)" ] ||
        die "a task is still running"
}

status() {
    creds
    aws ecs describe-services --region "$REGION" --cluster "$PREFIX-cluster" --services "$PREFIX-service" \
        --query 'services[0].{status:status,desired:desiredCount,running:runningCount}' --output table
    log "load balancers: $(aws elbv2 describe-load-balancers --region "$REGION" \
        --query 'LoadBalancers[].LoadBalancerName' --output text)"
    aws freetier get-account-plan-state --region us-east-1 \
        --query '{plan:accountPlanType,creditsUSD:accountPlanRemainingCredits.amount,expires:accountPlanExpirationDate}' \
        --output table
}

logs() { # [hours | YYYY-MM-DD]: hook decisions and ECS deployments, oldest first, UTC
    creds
    local from to
    if [[ ${1:-} =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
        from=$(date -ud "$1" +%s); to=$((from + 86400))
    else
        to=$(date +%s); from=$((to - ${1:-48} * 3600))
    fi
    log "admission hook decisions (log group /aws/lambda/$PREFIX-admission, kept 30 days), UTC:"
    aws logs filter-log-events --region "$REGION" --log-group-name "/aws/lambda/$PREFIX-admission" \
        --start-time "${from}000" --end-time "${to}000" --filter-pattern '?ALLOW ?DENY' \
        --query 'events[].[timestamp,message]' --output text |
        python3 -c 'import sys, datetime, re
for line in sys.stdin:
    t, _, m = line.partition("\t")
    m = re.search(r"(ALLOW|DENY) \S*?@(sha256:[0-9a-f]{12})[0-9a-f]*: (.*)", m.replace("\t", " "))
    if m:
        when = datetime.datetime.fromtimestamp(int(t) / 1000, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
        print(f"  {when}  {m[1]:5}  {m[2]}...  {m[3].strip()}")'
    log "ECS deployments of $PREFIX-service, UTC:"
    local arns
    arns=$(aws ecs list-service-deployments --region "$REGION" --cluster "$PREFIX-cluster" --service "$PREFIX-service" \
        --created-at "after=$from,before=$to" --query 'serviceDeployments[].serviceDeploymentArn' --output text)
    [ -n "$arns" ] && [ "$arns" != None ] || { log "  none in this window"; return 0; }
    # shellcheck disable=SC2086
    aws ecs describe-service-deployments --region "$REGION" --service-deployment-arns $arns \
        --query 'serviceDeployments[].[createdAt,status]' --output text | sort |
        python3 -c 'import sys, datetime
for line in sys.stdin:
    t, s = line.split()
    when = datetime.datetime.fromisoformat(t).astimezone(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    print(f"  {when}  {s}")'
}

[ -f "$TFVARS" ] || die "$TFVARS is missing"
case "${1:-}" in
    up)
        digest=$(live_digest)
        # the admission hook stays attached while asleep: the image and its proofs must be on ECR
        # before Terraform points the service at it, or the hook refuses it and ECS rolls back
        # to the revision without the load balancer
        if out ecr_repository_url >/dev/null 2>&1; then push_image "$digest"; fi
        apply 1 true "$digest"
        secret_value
        push_image "$digest"
        hook_tf apply
        attach_hook
        github_deploy
        check_alb
        log "up. Stop the hourly charges with: $0 sleep" ;;
    wake) # service and load balancer back, no GitHub run (the copy must already be up once)
        digest=$(live_digest)
        push_image "$digest"
        apply 1 true "$digest"
        secret_value
        [ "$(wait_deployment)" = SUCCESSFUL ] || die "ECS rolled the deployment back: see the log group /aws/lambda/$PREFIX-admission"
        check_alb ;;
    deploy) deploy && check_alb ;;
    copy) push_image "$(live_digest)" ;;   # the on-prem release to ECR with its proofs, verified; no deployment
    hook) hook_tf apply && attach_hook ;;
    fake) fake && check_alb ;;
    sleep)
        apply 0 false "$(live_digest)"
        stop_tasks
        log "asleep: no Fargate task, no load balancer. The KMS key, secret and image still bill a little." ;;
    destroy)
        [ ! -f "$AWS_DIR/admission.tfstate" ] || hook_tf destroy
        creds
        tf destroy -input=false -auto-approve -no-color -state="$STATE" -var-file="$TFVARS" \
            >"$AWS_DIR/destroy.txt" 2>&1 ||
            { grep -A4 '^Error' "$AWS_DIR/destroy.txt" >&2; die "destroy failed; rerun"; }
        grep '^Destroy complete' "$AWS_DIR/destroy.txt"
        aws logs delete-log-group --region "$REGION" \
            --log-group-name "/aws/ecs/containerinsights/$PREFIX-cluster/performance" 2>/dev/null || true ;;
    status) status ;;
    env) printf 'PROFILE=%s\nREGION=%s\nPREFIX=%s\nREPO=%s\nALB=%s\n' "$PROFILE" "$REGION" "$PREFIX" "$(out ecr_repository_url)" "$(out alb_dns_name)" ;;
    logs) logs "${2:-}" ;;
    *) die "usage: $0 {up|wake|deploy|copy|hook|fake|sleep|destroy|status|logs|env}" ;;
esac
