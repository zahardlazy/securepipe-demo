#!/usr/bin/env bash
# Demo: last 3 pipelines on the GitLab lab project (id 1).
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
read -r PAT < ~/secrets/gitlab-pat
curl -sS --cacert "$CA" --header "PRIVATE-TOKEN: $PAT" "https://gitlab.lab.local/api/v4/projects/1/pipelines?per_page=3" | python3 -c "import json,sys
print('%-10s %-10s %-28s %s' % ('PIPELINE', 'STATUS', 'REF', 'SHA'))
for p in json.load(sys.stdin):
    print('%-10s %-10s %-28s %s' % (p['id'], p['status'], p['ref'], p['sha'][:8]))"
