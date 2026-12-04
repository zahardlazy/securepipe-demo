#!/usr/bin/env bash
set -euo pipefail
CA="$HOME/lab-certs/lab-rootCA.pem"
status=$(docker inspect --format '{{.State.Health.Status}}' dojo-nginx)
[ "$status" = "healthy" ] || {
    echo "FAIL: dojo-nginx health is $status"
    exit 1
}
code=$(curl -sS -o /dev/null -w '%{http_code}' -m 15 --cacert "$CA" https://defectdojo.lab.local/login </dev/null)
[ "$code" = "200" ] || {
    echo "FAIL: DefectDojo login returned HTTP $code"
    exit 1
}
echo "PASS: DefectDojo container healthy and login HTTP 200"
