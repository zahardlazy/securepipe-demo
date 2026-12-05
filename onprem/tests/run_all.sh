#!/usr/bin/env bash
set -uo pipefail
cd "$HOME/securepipe-demo"
chmod +x onprem/tests/*.sh
fail=0
for t in onprem/tests/test_headlamp_rbac.sh onprem/tests/test_dojo_health.sh onprem/tests/test_policy_reports.sh onprem/tests/test_app_pull.sh onprem/tests/test_semgrep_scan.sh onprem/tests/test_endpoints.sh onprem/tests/test_portforward_recovery.sh onprem/tests/test_cluster_workers.sh onprem/tests/test_signed_commit.sh onprem/tests/test_harbor_immutability.sh onprem/tests/test_harbor_scanner.sh onprem/tests/test_sonarqube.sh onprem/tests/test_vlan_fabric.sh onprem/tests/test_pfsense_vm.sh onprem/tests/test_vlan_services.sh onprem/tests/test_signature_gate.sh; do
    echo "=== $t ==="
    bash "$t" || fail=1
done
for t in onprem/tests/test_quality_gate.py onprem/tests/test_dashboard_verifier.py onprem/tests/test_vlan_topology.py onprem/tests/test_pfsense_config.py onprem/tests/test_pfsense_policy.py onprem/tests/test_credential_rotation.py; do
    echo "=== $t ==="
    python3 "$t" || fail=1
done
exit "$fail"
