#!/usr/bin/env bash
# Task 2 acceptance test: GitLab CE reachable through edge over HTTPS.
# 1) container on lab network -> https://gitlab.lab.local/ (CA trusted, no -k)
# 2) WSL host -> same URL via curl --cacert
# Asserts HTTP 200 and a GitLab page body.
set -euo pipefail

CERT="$HOME/lab-certs/lab-rootCA.pem"

echo "--- 1. container -> edge -> gitlab (https, CA trusted, no -k) ---"
R1="$(docker run --rm --network lab -v "$HOME/lab-certs:/ca:ro" curlimages/curl:8.11.1 \
    sh -c 'curl -sSL --cacert /ca/lab-rootCA.pem -o /tmp/b -w CODE=%{http_code} https://gitlab.lab.local/ && echo && grep -q -i gitlab /tmp/b && echo GITLAB-PAGE-FOUND')"
echo "$R1"

echo "--- 2. WSL host -> edge -> gitlab (curl --cacert) ---"
R2="$(curl -sSL --cacert "$CERT" -o /tmp/task2-body -w CODE=%{http_code} https://gitlab.lab.local/ && echo && grep -q -i gitlab /tmp/task2-body && echo GITLAB-PAGE-FOUND)"
echo "$R2"

echo "--- 3. gitlab /-/health through edge (informational) ---"
curl -sS --cacert "$CERT" -w CODE=%{http_code} https://gitlab.lab.local/-/health; echo

echo "--- assertions ---"
echo "$R1" | grep -q CODE=200
echo "$R1" | grep -q GITLAB-PAGE-FOUND
echo "$R2" | grep -q CODE=200
echo "$R2" | grep -q GITLAB-PAGE-FOUND
echo "TASK2-GITLAB-TEST-PASSED"
