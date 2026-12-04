#!/usr/bin/env bash
# Remove only interfaces owned by the SecurePipe VLAN lab.
set -euo pipefail

for iface in \
    sp-veth-dev sp-veth-ci sp-veth-prod sp-veth-gl sp-veth-va \
    sp-veth-sec sp-veth-har sp-veth-k3s \
    sp-peer-dev sp-peer-ci sp-peer-prod sp-peer-gl sp-peer-va \
    sp-peer-sec sp-peer-har sp-peer-k3s \
    sp-tap-lan sp-trunk-br; do
    ip link del "$iface" 2>/dev/null || true
done
