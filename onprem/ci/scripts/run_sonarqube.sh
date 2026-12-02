#!/usr/bin/env bash
# Run inside the pinned SonarScanner CLI image. The lab CA is converted to the
# scanner's PKCS#12 truststore; TLS verification stays enabled (no -k flag).
set -euo pipefail

CA_CERT="${SONAR_CA_CERT:-/usr/local/share/ca-certificates/lab-rootCA.crt}"
SONAR_USER_HOME="${SONAR_USER_HOME:-/opt/sonar-scanner/.sonar}"
PROJECT_SETTINGS="${SONAR_PROJECT_SETTINGS:-onprem/sonarqube/sonar-project.properties}"

[ -r "$CA_CERT" ] || { echo "ERROR: lab CA is not mounted at $CA_CERT" >&2; exit 1; }
[ -r "$PROJECT_SETTINGS" ] || { echo "ERROR: missing $PROJECT_SETTINGS" >&2; exit 1; }
[ -n "${SONAR_TOKEN:-}" ] || { echo "ERROR: SONAR_TOKEN is not set" >&2; exit 1; }
export SONAR_HOST_URL="${SONAR_HOST_URL:-https://sonarqube.lab.local}"

mkdir -p "$SONAR_USER_HOME/ssl"
openssl pkcs12 -export -caname securepipe-lab-ca -nokeys \
  -in "$CA_CERT" -out "$SONAR_USER_HOME/ssl/truststore.p12" \
  -passout pass:changeit

sonar-scanner \
  -Dproject.settings="$PROJECT_SETTINGS" \
  -Dsonar.scanner.truststorePath="$SONAR_USER_HOME/ssl/truststore.p12" \
  -Dsonar.scanner.truststorePassword=changeit \
  -Dsonar.qualitygate.wait=true \
  -Dsonar.qualitygate.timeout=300
