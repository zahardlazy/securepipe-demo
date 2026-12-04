#!/usr/bin/env bash
# Task 1 acceptance test: edge proxy TLS routing to the dummy gitlab backend.
# 1) from a second container on the lab network (CA trusted via --cacert, NO -k)
# 2) from the WSL host (curl --cacert; /etc/hosts maps the names to 127.0.0.1)
# 3) port 80 must 301-redirect to https
set -euo pipefail

CERT="$HOME/lab-certs/lab-rootCA.pem"
command -v curl >/dev/null 2>&1 || { echo "ERROR: curl not installed on WSL host" >&2; exit 1; }

echo "--- 1. container -> edge -> dummy gitlab (https, CA trusted, no -k) ---"
R1="$(docker run --rm --network lab -v "$HOME/lab-certs:/ca:ro" curlimages/curl:8.11.1 \
    sh -c 'curl -sS --cacert /ca/lab-rootCA.pem -o /tmp/b -w CODE=%{http_code} https://gitlab.lab.local/ && echo && cat /tmp/b')"
echo "$R1"

echo "--- 2. WSL host -> edge -> dummy gitlab (curl --cacert) ---"
R2="$(curl -sS --cacert "$CERT" -o /tmp/task1-body -w CODE=%{http_code} https://gitlab.lab.local/ && echo && cat /tmp/task1-body)"
echo "$R2"

echo "--- 3. port 80 redirect (full headers) ---"
R3="$(curl -sI http://gitlab.lab.local/ | tr -d '\r')"
echo "$R3"

echo "--- assertions ---"
echo "$R1" | grep -q CODE=200
echo "$R1" | grep -q dummy-gitlab-backend
echo "$R2" | grep -q CODE=200
echo "$R2" | grep -q dummy-gitlab-backend
echo "$R3" | grep -qi '^HTTP/1.1 301'
echo "$R3" | grep -qi '^Location: https://gitlab.lab.local/'
echo "TASK1-EDGE-TEST-PASSED"
