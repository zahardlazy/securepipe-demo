#!/usr/bin/env bash
# The developer workstation of C1NE10 (VLAN 10, 192.168.1.50) at work: clone,
# sign a commit, push a branch to GitLab through pfSense, and show that the rest
# of the infrastructure is out of reach. Run as root.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
NS=sp-dev
ip netns list | grep -q "^$NS" || { echo "no $NS namespace: start securepipe-vlan" >&2; exit 1; }
mkdir -p "/etc/netns/$NS"
cat > "/etc/netns/$NS/hosts" <<HOSTS
127.0.0.1 localhost
192.168.10.10 gitlab.lab.local
192.168.10.20 vault.lab.local
192.168.10.40 harbor.lab.local
192.168.20.101 app.lab.local
HOSTS
in_dev() { ip netns exec "$NS" runuser -u starfall -- env HOME=/home/starfall GIT_TERMINAL_PROMPT=0 "$@"; }
in_dev bash -s <<'INNER'
set -euo pipefail
S=$HOME/secrets
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
AUTH=$(printf 'dev1:%s' "$(cat "$S/gitlab-dev1-pat")" | base64 -w0)
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=http.sslCAInfo GIT_CONFIG_VALUE_0="$HOME/lab-certs/lab-rootCA.pem" \
       GIT_CONFIG_KEY_1=http.extraHeader GIT_CONFIG_VALUE_1="Authorization: Basic $AUTH"
ip -4 -o addr show spv0 | awk '{print "workstation address " $4}'
git clone -q --depth 1 https://gitlab.lab.local/securepipe/securepipe-demo.git "$W/r"
echo "PASS: clone from VLAN 10 over HTTPS"
B=demo/dev-vlan-$(date +%s)
cd "$W/r"
git checkout -q -b "$B"
date -u > onprem/demo/.dev-vlan-marker
git add onprem/demo/.dev-vlan-marker
git -c user.name=dev1 -c user.email=dev1@lab.local -c gpg.format=ssh -c user.signingkey="$S/dev1-signing" \
    commit -q -S -m "demo: signed commit from the VLAN 10 workstation"
git push -q origin "$B"
echo "PASS: signed commit pushed from VLAN 10 ($B)"
git push -q origin --delete "$B"
for t in 192.168.10.20:8200 192.168.10.40:443 192.168.20.100:6443; do
    if timeout 4 bash -c "exec 3<>/dev/tcp/${t%:*}/${t#*:}" 2>/dev/null; then
        echo "FAIL: workstation reached $t"; exit 1
    fi
    echo "PASS: $t blocked by pfSense"
done
code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 --cacert "$HOME/lab-certs/lab-rootCA.pem" \
    --resolve app.lab.local:443:192.168.20.101 https://app.lab.local/health)
[ "$code" = 200 ] || { echo "FAIL: ingress answered $code"; exit 1; }
echo "PASS: application reachable through the worker ingress (HTTPS 200)"
INNER
