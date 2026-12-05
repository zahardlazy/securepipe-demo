#!/usr/bin/env bash
# P0-1 - Local CA + TLS certificates for the lab (mkcert).
# CA root stays in mkcert CAROOT (default ~/.local/share/mkcert) - OUTSIDE this repo.
# Leaf certs/keys are written to ~/lab-certs - OUTSIDE this repo.
# No private key or CA material is ever committed to git.
#
# v2: mkcert v1.4.4 has no -create-ca subcommand (Go flag error). The local CA
# is created automatically in CAROOT by the first cert-generation call below.
# No 'mkcert -install' either: installing into the Linux system trust store
# would need sudo; lab services get the CA cert mounted instead (see RUNLOG).
set -euo pipefail

command -v mkcert >/dev/null 2>&1 || { echo "ERROR: mkcert not installed. See onprem/docs/RUNLOG.md" >&2; exit 1; }

CERT_DIR="$HOME/lab-certs"
CAROOT="$(mkcert -CAROOT)"
HOSTS=(gitlab.lab.local vault.lab.local harbor.lab.local defectdojo.lab.local sonarqube.lab.local app.lab.local)

mkdir -p "$CERT_DIR"
echo "CAROOT: $CAROOT"

# One certificate per service (SAN = hostname + network alias).
for h in "${HOSTS[@]}"; do
    mkcert -cert-file "$CERT_DIR/$h.crt" -key-file "$CERT_DIR/$h.key" "$h"
done

# Copy the PUBLIC CA cert next to the leaf certs, for mounting into containers.
cp "$CAROOT/rootCA.pem" "$CERT_DIR/lab-rootCA.pem"

echo "--- generated files in $CERT_DIR ---"
ls -l "$CERT_DIR"
echo "CA private key (never commit, never copy): $CAROOT/rootCA-key.pem"
