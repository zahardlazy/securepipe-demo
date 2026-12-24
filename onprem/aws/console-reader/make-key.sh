#!/usr/bin/env bash
# Create the console's read-only AWS user (Terraform) and one access key for it, written straight into
# ~/.aws/credentials as profile "securepipe-console". The key is never printed or stored in a state file.
# Needs one valid admin session: aws login --profile securepipe. Run again to replace the key.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.local/bin:$PATH"
ADMIN=${ADMIN_PROFILE:-securepipe} KEY_PROFILE=securepipe-console REGION=ap-southeast-2
STATE=${SP_AWS_DIR:-$HOME/securepipe-demo/infra/.local}/console-reader.tfstate
eval "$(aws configure export-credentials --profile "$ADMIN" --format env)"
terraform init -input=false >/dev/null
terraform apply -input=false -auto-approve -no-color -state="$STATE" | grep -E '^(Apply complete|Error)'
user=$(terraform output -state="$STATE" -raw user)
for old in $(aws iam list-access-keys --user-name "$user" --query 'AccessKeyMetadata[].AccessKeyId' --output text); do
    aws iam delete-access-key --user-name "$user" --access-key-id "$old"
done
read -r id secret < <(aws iam create-access-key --user-name "$user" \
    --query 'AccessKey.[AccessKeyId,SecretAccessKey]' --output text)
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_CREDENTIAL_EXPIRATION
aws configure set aws_access_key_id "$id" --profile "$KEY_PROFILE"
aws configure set aws_secret_access_key "$secret" --profile "$KEY_PROFILE"
aws configure set region "$REGION" --profile "$KEY_PROFILE"
unset id secret
chmod 600 ~/.aws/credentials
echo "key for $user stored in ~/.aws/credentials as profile $KEY_PROFILE"
