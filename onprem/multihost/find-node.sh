#!/usr/bin/env bash
# onprem/multihost/find-node.sh - machine 1: find the PC that ran the invite line.
#
#   find-node.sh CODE [TIMEOUT_SECONDS]      prints "FOUND <ip> <host-key-fingerprint>"
#
# join-windows.ps1 writes /root/.securepipe-hello on machine 2:
#   HMAC-SHA256(key = CODE, message = its SSH host key fingerprint)
# CODE exists only in the invite line that was pasted on machine 2. This script
# scans machine 1's LAN for SSH servers, and for each one:
#   1. reads the host key (ssh-keyscan) and computes the HMAC it expects;
#   2. logs in with that exact key pinned (only a PC holding machine 1's public key
#      lets it in) and reads the hello file;
#   3. accepts the PC only if the HMAC matches, then pins its host key in
#      ~/.ssh/securepipe_known_hosts for add-node.sh.
# A LAN host that answers on port 22 but never saw CODE cannot produce the HMAC, and a
# man in the middle shows a different host key, so its HMAC does not match either.
set -euo pipefail
CODE=${1:?usage: find-node.sh CODE [TIMEOUT_SECONDS]}
TIMEOUT=${2:-1800}
KEY=$HOME/.ssh/securepipe_node2
KNOWN=$HOME/.ssh/securepipe_known_hosts
say() { printf '[find-node] %s\n' "$*" >&2; }

# Machine 1 runs in WSL (NAT), so the LAN is read from Windows; SUBNET=a.b.c overrides.
lan_prefix() {
    [ -n "${SUBNET:-}" ] && { echo "$SUBNET"; return; }
    local cidr
    cidr=$(powershell.exe -NoProfile -Command '$r=Get-NetRoute -DestinationPrefix 0.0.0.0/0 | Sort-Object RouteMetric,InterfaceMetric | Select-Object -First 1; $a=Get-NetIPAddress -AddressFamily IPv4 -InterfaceIndex $r.InterfaceIndex | Select-Object -First 1; "$($a.IPAddress)/$($a.PrefixLength)"' 2>/dev/null | tr -d '\r')
    [[ $cidr =~ ^([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+/[0-9]+$ ]] \
        || { say "cannot read machine 1's LAN address (got '$cidr'); set SUBNET=a.b.c"; exit 1; }
    echo "${BASH_REMATCH[1]}"
}

prefix=$(lan_prefix)
say "looking for the new machine on $prefix.0/24 (up to ${TIMEOUT}s)"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
deadline=$(( $(date +%s) + TIMEOUT )); round=0
while [ "$(date +%s)" -lt "$deadline" ]; do
    round=$((round + 1))
    seq 1 254 | sed "s/^/$prefix./" > "$work/hosts"
    ssh-keyscan -T 2 -t ed25519 -f "$work/hosts" 2>/dev/null > "$work/keys" || true
    while read -r host type b64; do
        [ "$type" = ssh-ed25519 ] || continue
        printf '%s %s %s\n' "$host" "$type" "$b64" > "$work/kh"
        fp=$(ssh-keygen -lf "$work/kh" | awk '{print $2}')
        want=$(printf '%s' "$fp" | openssl dgst -sha256 -hmac "$CODE" | awk '{print $NF}')
        got=$(ssh -n -i "$KEY" -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$work/kh" \
                  -o ConnectTimeout=4 "root@$host" 'cat /root/.securepipe-hello 2>/dev/null' 2>/dev/null || true)
        if [ -n "$got" ] && [ "$got" = "$want" ]; then
            touch "$KNOWN"; chmod 600 "$KNOWN"
            grep -v "^$host " "$KNOWN" > "$work/known" || true
            cat "$work/kh" >> "$work/known"; cat "$work/known" > "$KNOWN"
            say "machine found at $host (host key $fp, proved with the invite code)"
            echo "FOUND $host $fp"
            exit 0
        fi
    done < "$work/keys"
    [ $((round % 6)) -eq 1 ] && say "not found yet: waiting for the invite line to finish on the new machine"
    sleep 5
done
say "no machine answered with the invite code within ${TIMEOUT}s"
exit 1
