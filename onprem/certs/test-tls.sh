#!/usr/bin/env bash
# P0-1 acceptance test: prove the lab CA + certificates work service-to-service.
# Runs a THROWAWAY nginx on the 'lab' network serving HTTPS with the
# gitlab.lab.local certificate, then curls it from a second container on the
# same network that trusts the lab CA (no -k). Exit 0 only on HTTP 200.
# Both containers are removed when the script exits.
set -euo pipefail

CERT_DIR="$HOME/lab-certs"
NGINX_NAME="p01-test-nginx"
CURL_NAME="p01-test-curl"

cleanup() {
    docker rm -f "$NGINX_NAME" "$CURL_NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "--- 1. start throwaway nginx (gitlab.lab.local cert) on network lab ---"
docker run -d --rm --name "$NGINX_NAME" \
    --network lab --network-alias gitlab.lab.local \
    -v "$CERT_DIR/gitlab.lab.local.crt:/etc/nginx/tls/tls.crt:ro" \
    -v "$CERT_DIR/gitlab.lab.local.key:/etc/nginx/tls/tls.key:ro" \
    nginx:stable-alpine >/dev/null

echo "--- 2. configure TLS server block ---"
docker exec -i "$NGINX_NAME" sh -c 'cat > /etc/nginx/conf.d/tls.conf' <<'EOF'
server {
    listen 443 ssl;
    server_name gitlab.lab.local;
    ssl_certificate     /etc/nginx/tls/tls.crt;
    ssl_certificate_key /etc/nginx/tls/tls.key;
    location / { return 200 "P0-1 TLS OK\n"; }
}
EOF
docker exec "$NGINX_NAME" nginx -t
docker exec "$NGINX_NAME" nginx -s reload
sleep 2

echo "--- 3. curl from a second container on the lab network (CA trusted, no -k) ---"
RESULT="$(docker run --rm --name "$CURL_NAME" \
    --network lab --user root \
    -v "$CERT_DIR/lab-rootCA.pem:/usr/local/share/ca-certificates/lab-rootCA.crt:ro" \
    curlimages/curl:8.11.1 \
    sh -c '
      if update-ca-certificates >/dev/null 2>&1; then
        CODE=$(curl -sS -o /tmp/body -w "%{http_code}" https://gitlab.lab.local/)
        echo "TRUST_MODE=system-trust-store"
      else
        CODE=$(curl -sS --cacert /usr/local/share/ca-certificates/lab-rootCA.crt -o /tmp/body -w "%{http_code}" https://gitlab.lab.local/)
        echo "TRUST_MODE=cacert-flag"
      fi
      echo "HTTP_CODE=$CODE"
      echo "BODY=$(cat /tmp/body)"
    ')"
echo "$RESULT"

echo "--- 4. assert HTTP 200 and expected body ---"
echo "$RESULT" | grep -q "HTTP_CODE=200"
echo "$RESULT" | grep -q "BODY=P0-1 TLS OK"
echo "P0-1 TLS TEST PASSED"
echo "--- 5. throwaway containers removed on exit ---"
