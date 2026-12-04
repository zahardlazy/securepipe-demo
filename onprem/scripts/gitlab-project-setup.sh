#!/usr/bin/env bash
# Task 1: create root PAT (api scope) via gitlab-rails runner, then group
# securepipe + EMPTY project securepipe-demo via the GitLab API; set CI config
# path to onprem/ci/.gitlab-ci.yml.
# PAT goes only to ~/secrets/gitlab-pat (600, never printed); API calls carry
# it via a curl stdin config file (-K -) so it never appears in argv or ps.
set -euo pipefail
SECRETS="$HOME/secrets"
CA="$HOME/lab-certs/lab-rootCA.pem"
PAT_FILE="$SECRETS/gitlab-pat"
GITLAB=https://gitlab.lab.local

[ -r "$CA" ] || { echo "ERROR: $CA missing" >&2; exit 1; }

if [ ! -s "$PAT_FILE" ]; then
    ( umask 077
      docker exec gitlab gitlab-rails runner 't = PersonalAccessToken.create!(user: User.find_by(username: "root"), name: "agent-api-pat", scopes: ["api"], expires_at: 7.days.from_now.to_date); puts t.token' | tail -n1 > "$PAT_FILE" )
    chmod 600 "$PAT_FILE"
    grep -q '^glpat-' "$PAT_FILE" || { echo "ERROR: PAT file does not hold a glpat- token" >&2; exit 1; }
    echo "PAT created -> ~/secrets/gitlab-pat (not printed)"
else
    echo "PAT already present"
fi

api() { printf 'header = "PRIVATE-TOKEN: %s"\n' "$(cat "$PAT_FILE")" | curl -sS -K - --cacert "$CA" "$@"; }

code="$(api -o /dev/null -w '%{http_code}' -X POST "$GITLAB/api/v4/groups" -H 'Content-Type: application/json' -d '{ "name": "securepipe", "path": "securepipe" }')"
if [ "$code" = 201 ]; then
    echo "group securepipe created"
elif [ "$(api -o /dev/null -w '%{http_code}' "$GITLAB/api/v4/groups/securepipe")" = 200 ]; then
    echo "group securepipe already present"
else
    echo "ERROR: group create returned $code" >&2; exit 1
fi
GID="$(api "$GITLAB/api/v4/groups/securepipe" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
echo "group id: $GID"

code="$(api -o /dev/null -w '%{http_code}' -X POST "$GITLAB/api/v4/projects" -H 'Content-Type: application/json' -d "{ \"name\": \"securepipe-demo\", \"path\": \"securepipe-demo\", \"namespace_id\": $GID, \"initialize_with_readme\": false }")"
if [ "$code" = 201 ]; then
    echo "project securepipe-demo created (empty)"
elif [ "$(api -o /dev/null -w '%{http_code}' "$GITLAB/api/v4/projects/securepipe%2Fsecurepipe-demo")" = 200 ]; then
    echo "project already present"
else
    echo "ERROR: project create returned $code" >&2; exit 1
fi
PID="$(api "$GITLAB/api/v4/projects/securepipe%2Fsecurepipe-demo" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
echo "project id: $PID"

code="$(api -o /dev/null -w '%{http_code}' -X PUT "$GITLAB/api/v4/projects/$PID" -H 'Content-Type: application/json' -d '{ "ci_config_path": "onprem/ci/.gitlab-ci.yml" }')"
[ "$code" = 200 ] || { echo "ERROR setting ci_config_path: $code" >&2; exit 1; }
echo "ci_config_path = onprem/ci/.gitlab-ci.yml"
echo GITLAB-PROJECT-SETUP-DONE
