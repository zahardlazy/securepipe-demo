#!/usr/bin/env bash
# onprem/scripts/aws-demo.sh - the AWS fallback in one command.
#
#   up       build or wake the lab, copy the image the on-prem cluster runs (with
#            signature and attestations) to ECR, deploy through GitHub Actions
#   sleep    stop what costs by the hour (Fargate task, load balancer); keep the
#            image, IAM, OIDC trust and network for the next "up"
#   destroy  remove everything
#   status   what is running
#
# Needs: aws login --profile securepipe, and gh auth login.
set -euo pipefail
REPO_DIR=$(cd "$(dirname "$0")/../.." && pwd)
cd "$REPO_DIR"
export PATH="$HOME/.local/bin:$PATH"
PROFILE=securepipe REGION=ap-southeast-2 PREFIX=securepipe-lab GH_REPO=zahardlazy/securepipe-demo
# state and variables are untracked; they stay in the main checkout
AWS_DIR=${SP_AWS_DIR:-$HOME/securepipe-demo/infra/.local}
TFVARS=$AWS_DIR/aws.tfvars STATE=$AWS_DIR/aws.tfstate
SECRET=$PREFIX/runtime/demo-token

die() { printf '[aws] ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '[aws] %s\n' "$*"; }
creds() { # session credentials are short-lived: refresh before each long step
    local env
    env=$(aws configure export-credentials --profile "$PROFILE" --format env 2>/dev/null) ||
        die "no AWS session: aws login --profile $PROFILE"
    eval "$env"
}
tf() { terraform -chdir="$REPO_DIR/infra" "$@"; }
out() { tf output -state="$STATE" -raw "$1"; }

live_digest() {
    local image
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
    local digest=$1 registry repo work
    creds
    repo=$(out ecr_repository_url)
    registry=${repo%%/*}
    if aws ecr describe-images --region "$REGION" --repository-name "${repo#*/}" \
        --image-ids "imageDigest=$digest" >/dev/null 2>&1; then
        log "ECR already holds $digest"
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
                "$repo:onprem-${digest:7:12}" >/dev/null
        ) || { rm -rf "$work"; die "image copy failed"; }
        rm -rf "$work"
        aws ecr get-login-password --region "$REGION" |
            python3 onprem/scripts/copy-referrers.py "$digest" "$registry" "${repo#*/}"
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

[ -f "$TFVARS" ] || die "$TFVARS is missing"
case "${1:-}" in
    up)
        digest=$(live_digest)
        apply 1 true "$digest"
        secret_value
        push_image "$digest"
        github_deploy
        check_alb
        log "up. Stop the hourly charges with: $0 sleep" ;;
    sleep)
        apply 0 false "$(live_digest)"
        stop_tasks
        log "asleep: no Fargate task, no load balancer. The KMS key, secret and image still bill a little." ;;
    destroy)
        creds
        tf destroy -input=false -auto-approve -no-color -state="$STATE" -var-file="$TFVARS" \
            >"$AWS_DIR/destroy.txt" 2>&1 ||
            { grep -A4 '^Error' "$AWS_DIR/destroy.txt" >&2; die "destroy failed; rerun"; }
        grep '^Destroy complete' "$AWS_DIR/destroy.txt"
        aws logs delete-log-group --region "$REGION" \
            --log-group-name "/aws/ecs/containerinsights/$PREFIX-cluster/performance" 2>/dev/null || true ;;
    status) status ;;
    *) die "usage: $0 {up|sleep|destroy|status}" ;;
esac
