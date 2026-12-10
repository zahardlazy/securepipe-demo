#!/usr/bin/env bash
# onprem/multihost/add-node.sh - add a second machine to the lab with one command.
#
# Run on machine 1 as the lab user, from the repository (root parts go through
# wsl.exe -u root). See onprem/docs/multihost.md for the steps before this one.
#
#   HOSTKEY=SHA256:... add-node.sh ssh root@<machine-2-ip>   a real second machine
#   add-node.sh docker sp-m2sim 172.30.0.2                    a rehearsal container
#
# HOSTKEY is the fingerprint printed on machine 2 by
#   ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
# and is only needed the first time; it is then pinned in ~/.ssh/securepipe_known_hosts.
#
# Steps: preflight -> one-time join token -> copy bundle and node.sh -> WireGuard
# keys -> tunnel + VLAN 200 + k3s agent -> wait Ready -> delete the join token ->
# isolation check against a same-zone baseline -> boot unit for the tunnel.
# Secrets travel inside the SSH or docker channel and are never printed.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
KUBECTL=${KUBECTL:-$HOME/.local/bin/kubectl}
NODE_NAME=${NODE_NAME:-sp-node-m2}
REMOTE_DIR=/root/securepipe-node
SERVER=k3d-securepipe-server-0
KNOWN=$HOME/.ssh/securepipe_known_hosts
mode=${1:-} target=${2:-}
start=$(date +%s)

log() { printf '[add-node %3ss] %s\n' "$(( $(date +%s) - start ))" "$*"; }
die() { printf '[add-node] ERROR: %s\n' "$*" >&2; exit 1; }
asroot() { wsl.exe -d Ubuntu-24.04 -u root -- "$@" </dev/null | tr -d '\r'; }
ready() { [ "$("$KUBECTL" get node "$NODE_NAME" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" = True ]; }

case "$mode" in
    ssh)
        [ -n "$target" ] || die "usage: HOSTKEY=SHA256:... $0 ssh root@<machine-2-ip>"
        host=${target#*@}; endpoint=${ENDPOINT:-$host}
        [ -s "$HOME/.ssh/securepipe_node2" ] || die "SSH key ~/.ssh/securepipe_node2 missing: run multihost/invite.sh first"
        if ! ssh-keygen -F "$host" -f "$KNOWN" >/dev/null 2>&1; then
            [ -n "${HOSTKEY:-}" ] || die "machine 2's host key is not pinned yet. On machine 2 run: sudo ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub ; then rerun with HOSTKEY=SHA256:..."
            scanned=$(ssh-keyscan -T 10 -t ed25519 "$host" 2>/dev/null) || true
            [ -n "$scanned" ] || die "no SSH answer from $host:22 (sshd running? Windows firewall rule for port 22?)"
            fp=$(ssh-keygen -lf - <<<"$scanned" | awk '{print $2}')
            [ "$fp" = "$HOSTKEY" ] || die "host key of $host is $fp, expected $HOSTKEY - not connecting"
            install -m 600 /dev/null "$KNOWN.tmp"; cat "$KNOWN" 2>/dev/null >> "$KNOWN.tmp" || true
            echo "$scanned" >> "$KNOWN.tmp"; mv "$KNOWN.tmp" "$KNOWN"
            log "host key $fp pinned"
        fi
        SSH=(ssh -i "$HOME/.ssh/securepipe_node2" -o BatchMode=yes -o StrictHostKeyChecking=yes
             -o UserKnownHostsFile="$KNOWN" -o ConnectTimeout=10 "$target")
        remote() { "${SSH[@]}" "$@"; }
        push() { tar -C "$1" -cf - . | "${SSH[@]}" "rm -rf $REMOTE_DIR && mkdir -m 700 $REMOTE_DIR && tar -C $REMOTE_DIR -xf -"; }
        ;;
    docker)
        endpoint=${3:?container address}
        remote() { docker exec -i "$target" "$@"; }
        push() { remote sh -c "rm -rf $REMOTE_DIR && mkdir -m 700 $REMOTE_DIR"; tar -C "$1" -cf - . | docker exec -i "$target" tar -C "$REMOTE_DIR" -xf -; }
        ;;
    *) echo "usage: HOSTKEY=SHA256:... $0 ssh root@<machine-2-ip> | $0 docker CONTAINER ADDRESS" >&2; exit 2 ;;
esac

# --- preflight on machine 1 -------------------------------------------------
"$KUBECTL" get node "$SERVER" >/dev/null 2>&1 || die "cluster not reachable (kubectl $KUBECTL, node $SERVER) - is the lab up?"
for f in "$HOME/lab-certs/lab-rootCA.pem" "$HOME/secrets/registries.yaml"; do [ -s "$f" ] || die "missing $f"; done
[ "$(asroot sh -c 'ip link show sp-br-trunk >/dev/null 2>&1 && echo up')" = up ] || die "VLAN fabric is down (securepipe-pfsense / securepipe-vlan)"
pf_rules() { asroot sh -c 'grep -c "machine 2" /var/lib/securepipe-pfsense/config.xml 2>/dev/null || true'; }
if [ "$(pf_rules)" -lt 2 ]; then
    log "pfSense has no rules for machine 2 yet: loading them (pfsense/apply-config.sh)"
    asroot bash "$HERE/../pfsense/apply-config.sh" | sed 's/^/    /'
    [ "$(pf_rules)" -ge 2 ] || die "pfSense rules for machine 2 did not load (see output above)"
fi
remote true || die "cannot reach $target"
log "preflight OK; connected to $target (tunnel endpoint $endpoint)"

bundle=$(mktemp -d)
token_id=""
cleanup() {
    remote sh -c "rm -rf $REMOTE_DIR" >/dev/null 2>&1 || true
    [ -n "$token_id" ] && docker exec "$SERVER" k3s token delete "$token_id" >/dev/null 2>&1 || true
    rm -rf "$bundle"
}
trap cleanup EXIT

# One-time bootstrap token: it can join an agent and nothing else, and it is
# deleted below once the node is Ready (tested: the agent keeps working and
# restarts fine without it). The server token never leaves machine 1.
docker exec "$SERVER" k3s token create --ttl 30m --description "securepipe $NODE_NAME join" > "$bundle/token"
token_id=$(sed -E 's/.*::([a-z0-9]{6})\..*/\1/' "$bundle/token")
cp "$HOME/lab-certs/lab-rootCA.pem" "$bundle/lab-rootCA.pem"
cp "$HOME/secrets/registries.yaml" "$bundle/registries.yaml"
cp "$HERE/node.sh" "$bundle/node.sh"
chmod 600 "$bundle"/*
push "$bundle"
log "bundle copied (node.sh, one-time join token $token_id, lab CA, registry config)"

node_pub=$(remote bash "$REMOTE_DIR/node.sh" pubkey | tail -1)
server_pub=$(asroot bash "$HERE/link-server.sh" pubkey | tail -1)
[ ${#node_pub} = 44 ] && [ ${#server_pub} = 44 ] || die "WireGuard key exchange failed"
log "WireGuard keys exchanged"

remote env NODE_NAME="$NODE_NAME" bash "$REMOTE_DIR/node.sh" up "$server_pub" "$REMOTE_DIR" > "$bundle/node.log" 2>&1 &
node_job=$!
if ! asroot bash "$HERE/link-server.sh" up "$endpoint" "$node_pub"; then
    sleep 5; echo "--- machine 2 output ---" >&2; cat "$bundle/node.log" >&2; exit 1
fi
if ! wait "$node_job"; then echo "--- machine 2 output ---" >&2; cat "$bundle/node.log" >&2; exit 1; fi
sed 's/^/    /' "$bundle/node.log"

log "waiting for $NODE_NAME to be Ready (up to 300 s; the first join downloads k3s, 75 MB)"
for _ in $(seq 1 60); do ready && break; sleep 5; done
ready || die "$NODE_NAME not Ready after 300 s - on machine 2: journalctl -u securepipe-node (or /var/log/securepipe-node.log)"
"$KUBECTL" get node "$NODE_NAME" -o wide
docker exec "$SERVER" k3s token delete "$token_id" >/dev/null && token_id=""
log "join token deleted on the server"

log "isolation from machine 2 (baseline first: each denied service answers inside its own zone):"
docker exec gitlab-runner bash -c 'for p in 192.168.10.20:8200 192.168.10.10:443 192.168.10.30:8080; do timeout 3 bash -c "</dev/tcp/${p%:*}/${p#*:}" 2>/dev/null && echo "  baseline $p listening (from VLAN 100)" || { echo "  baseline $p NOT listening"; exit 1; }; done' \
    || die "baseline failed: a service that machine 2 must not reach is not even listening, so BLOCKED would prove nothing"
remote bash /var/lib/securepipe-node/node.sh check

# a real machine 2 gets its tunnel back after machine 1 restarts; a rehearsal container does not
[ "$mode" = ssh ] && asroot bash "$HERE/link-server.sh" install
log "DONE: $NODE_NAME joined VLAN 200 and the cluster. Next: bash $HERE/verify-node.sh"
