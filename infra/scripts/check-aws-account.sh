#!/usr/bin/env bash
# Refuse AWS operations unless OIDC resolved to the explicitly configured lab account.
set -euo pipefail

: "${AWS_LAB_ACCOUNT_ID:?Set AWS_LAB_ACCOUNT_ID to the approved 12-digit lab account}"
: "${AWS_REGION:?Set AWS_REGION}"
: "${AWS_ROLE_ARN:?Set AWS_ROLE_ARN to the approved lab role}"

if [[ ! "$AWS_LAB_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
  printf '%s\n' 'AWS_LAB_ACCOUNT_ID must contain exactly 12 digits.' >&2
  exit 1
fi

if [[ "$AWS_LAB_ACCOUNT_ID" == "000000000000" ]]; then
  printf '%s\n' 'The LocalStack sentinel account is not allowed in a real AWS workflow.' >&2
  exit 1
fi

expected_role_prefix="arn:aws:iam::${AWS_LAB_ACCOUNT_ID}:role/"
if [[ "$AWS_ROLE_ARN" != "$expected_role_prefix"* ]]; then
  printf '%s\n' 'AWS_ROLE_ARN does not belong to the approved lab account.' >&2
  exit 1
fi

actual_account=$(aws sts get-caller-identity \
  --region "$AWS_REGION" \
  --query Account \
  --output text)

if [[ "$actual_account" != "$AWS_LAB_ACCOUNT_ID" ]]; then
  printf '%s\n' 'OIDC caller account does not match AWS_LAB_ACCOUNT_ID; refusing AWS operations.' >&2
  exit 1
fi

printf '%s\n' 'AWS account guard PASS: OIDC caller matches the configured isolated lab account.'
