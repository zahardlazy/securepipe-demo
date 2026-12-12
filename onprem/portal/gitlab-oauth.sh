#!/usr/bin/env bash
# onprem/portal/gitlab-oauth.sh [slug name redirect_uri scopes]
# The GitLab OAuth application behind a console's sign-in; without arguments, the portal's.
# Creates it once (instance-wide, confidential, users are asked for consent)
# and keeps the client id and secret in ~/secrets (600). Prints no secret.
# To start over: delete the application in GitLab (Admin > Applications) and the two files.
set -euo pipefail
umask 077
SLUG=${1:-portal} NAME=${2:-SecurePipe Portal}
REDIRECT=${3:-http://localhost:7007/api/auth/gitlab/handler/frame} SCOPES=${4:-read_user}
S=$HOME/secrets
ID=$S/gitlab-oauth-$SLUG-client-id
SECRET=$S/gitlab-oauth-$SLUG-client-secret
[ -s "$ID" ] && [ -s "$SECRET" ] && { echo "[$SLUG] GitLab OAuth application: already set up" >&2; exit 0; }
API=https://gitlab.lab.local/api/v4
curl -fsS --cacert "$HOME/lab-certs/lab-rootCA.pem" -H @<(printf 'PRIVATE-TOKEN: %s' "$(cat "$S/gitlab-pat")") \
    --data-urlencode "name=$NAME" \
    --data-urlencode "redirect_uri=$REDIRECT" \
    --data-urlencode "scopes=$SCOPES" --data-urlencode "confidential=true" \
    "$API/applications" |
  python3 -c 'import json,sys
d = json.load(sys.stdin)
open(sys.argv[1], "w").write(d["application_id"]); open(sys.argv[2], "w").write(d["secret"])' "$ID" "$SECRET"
echo "[$SLUG] GitLab OAuth application created; credentials in $ID and $SECRET" >&2
