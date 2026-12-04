#!/usr/bin/env bash
# onprem/tests/test_vlan_fabric.sh - run the 802.1Q fabric self-test.
#
# Skips (exit 0) when not root or when the fabric has not been built, so
# run_all.sh stays green on a machine that has never run setup-root.sh; the
# privileged fabric is a one-time host setup, not something every test run
# should create.
set -uo pipefail
cd "$(dirname "$0")/../.."
SELFTEST=onprem/pfsense/fabric-selftest.sh
[ -f "$SELFTEST" ] || { echo "SKIP: $SELFTEST missing"; exit 0; }
if [ "$(id -u)" != 0 ]; then
    echo "SKIP: VLAN fabric test needs root (wsl -d Ubuntu-24.04 -u root -- bash onprem/tests/test_vlan_fabric.sh)"
    exit 0
fi
if ! ip link show sp-br-trunk >/dev/null 2>&1; then
    echo "SKIP: sp-br-trunk is not present - run onprem/pfsense/setup-root.sh up"
    exit 0
fi
if ip link show sp-t-vault >/dev/null 2>&1; then
    echo "SKIP: lab services hold the self-test addresses (onprem/pfsense/vlan-services.sh down first)"
    exit 0
fi
bash "$SELFTEST" || { echo "FAIL: VLAN fabric self-test"; exit 1; }
echo "PASS: VLAN fabric (802.1Q VLANs 10/100/200, L2 isolation, trunk routing)"
