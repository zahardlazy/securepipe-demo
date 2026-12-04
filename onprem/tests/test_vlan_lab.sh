#!/usr/bin/env bash
# Live acceptance test for the isolated OPNsense VLAN lab.
set -uo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
LAB="$ROOT/onprem/vlan-lab/vlan-lab.sh"
fail=0

pass() { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

if [ ! -x "$LAB" ]; then
    bad "missing executable VLAN lab controller: $LAB"
    exit 1
fi

"$LAB" status --quiet || { bad "VLAN lab is not running"; exit 1; }
pass "VLAN lab controller reports running"

for container in sp-router sp-dev sp-ci sp-prod sp-gitlab sp-vault sp-security sp-harbor sp-k3s-control; do
    state=$(docker inspect --format '{{.State.Running}}' "$container" 2>/dev/null || true)
    if [ "$state" = true ]; then
        pass "container $container is running"
    else
        bad "container $container is not running"
    fi
done

if [ "$fail" -eq 0 ]; then
    for container in sp-dev sp-ci sp-prod; do
        if docker exec "$container" python3 /probe/runtime_checks.py; then
            pass "$container routing/firewall matrix"
        else
            bad "$container routing/firewall matrix"
        fi
    done
fi

if [ "$fail" -eq 0 ]; then
    if "$LAB" verify --quiet; then
        pass "tagged trunk and router configuration verification"
    else
        bad "tagged trunk and router configuration verification"
    fi
fi

if [ "$fail" -eq 0 ]; then
    echo "VLAN LAB ACCEPTANCE: PASS"
else
    echo "VLAN LAB ACCEPTANCE: FAIL"
fi
exit "$fail"
